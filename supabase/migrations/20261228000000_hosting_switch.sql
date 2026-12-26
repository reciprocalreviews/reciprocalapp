-- Venues can choose to have papers reviewed here (#59, #291). A steward enables it, an admin
-- chooses it, and it needs a manuscript ID pattern and two people who could each handle a paper
-- the other can't. Everything starts switched off.
--
-- Also: clients no longer insert submissions directly. create_submission and
-- bulk_import_submissions are the only ways in, as they already were for the app.

drop policy if exists "anyone can create submissions, admins and editors for imports" on public.submissions;

revoke insert on public.submissions from authenticated, anon;

create type public.submission_stage as enum('submitted', 'withdrawn');

alter type public.submission_stage OWNER to "postgres";

alter table public.venues
	add column hosting_enabled boolean default false not null,
	add column hosts_reviews boolean default false not null,
	add column review_waits_for_payment boolean default true not null,
	add column manuscript_id_pattern text default null constraint venues_manuscript_id_pattern_check check (
		manuscript_id_pattern is null
		or (
			char_length(manuscript_id_pattern)<=40
			and char_length(manuscript_id_pattern)-char_length(replace(manuscript_id_pattern, '{number}', ''))=8
			and replace(
				replace(manuscript_id_pattern, '{number}', ''),
				'{year}',
				''
			)~'^[A-Za-z0-9._-]*$'
		)
	),
	add constraint venues_hosting_check check (
		not hosts_reviews
		or (
			hosting_enabled
			and manuscript_id_pattern is not null
		)
	);

grant update (review_waits_for_payment, manuscript_id_pattern) on public.venues to authenticated;

alter table public.submissions
	add column hosted boolean not null default false,
	add column stage public.submission_stage default null,
	add column abstract text default null constraint submissions_abstract_check check (char_length(abstract)<=10000),
	add column submitter uuid default null references public.scholars (id) on delete set null,
	add constraint submissions_hosted_check check (hosted=(stage is not null));

grant select (hosted, stage, abstract) on public.submissions to anon, authenticated;

-- _venue_cover: everyone who could handle any paper at a venue that they aren't recused from: its
-- admins, and its active volunteers in the top role. A venue that hosts reviewing needs two, so
-- that a paper one of them wrote, or declared a conflict with, still has somebody.
create or replace function public._venue_cover (_venue uuid) returns table (scholar uuid) language plpgsql stable security definer
set
	search_path='' as $function$
begin
	return query
	select unnest(v.admins) from public.venues v where v.id = _venue
	union
	select vo.scholarid
	from public.volunteers vo
	join public.roles r on r.id = vo.roleid
	where r.venueid = _venue and r.priority = 0 and vo.active and vo.accepted = 'accepted';
end;
$function$;

alter function public._venue_cover (uuid) OWNER to "postgres";

revoke
execute on function public._venue_cover (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- venue_cover: the same, for the venue's admins and stewards. Nobody else is told: a role's
-- roster can be hidden.
create or replace function public.venue_cover (_venue uuid) returns table (scholar uuid) language plpgsql stable security definer
set
	search_path='' as $function$
begin
	if public.isAdmin(_venue) or public.isSteward() then
		return query select c.scholar from public._venue_cover(_venue) c order by 1;
	end if;
end;
$function$;

alter function public.venue_cover (uuid) OWNER to "postgres";

revoke
execute on function public.venue_cover (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.venue_cover (uuid) to authenticated;

-- set_venue_hosting_enabled: a steward lets a venue host reviewing here, or stops it. Stopping
-- also returns the venue's new papers to its own system; hosted papers under way are unaffected.
create or replace function public.set_venue_hosting_enabled (_venue uuid, _enabled boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public.isSteward() then
		raise exception 'Only a steward can enable hosting' using errcode = 'RR010';
	end if;
	update public.venues
	set hosting_enabled = _enabled, hosts_reviews = hosts_reviews and _enabled
	where id = _venue;
	if not found then
		raise exception 'Venue not found';
	end if;
end;
$function$;

alter function public.set_venue_hosting_enabled (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.set_venue_hosting_enabled (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_hosting_enabled (uuid, boolean) to authenticated;

-- set_venue_hosts_reviews: an admin chooses whether new papers are reviewed here.
create or replace function public.set_venue_hosts_reviews (_venue uuid, _hosts boolean) returns void language plpgsql security definer
set
	search_path='' as $function$
declare
	_row public.venues;
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only this venue''s admins can choose where reviewing happens' using errcode = 'RR006';
	end if;
	select * into _row from public.venues where id = _venue for update;
	if _hosts then
		if not _row.hosting_enabled then
			raise exception 'Hosting is not enabled for this venue' using errcode = 'RR043';
		end if;
		if _row.manuscript_id_pattern is null then
			raise exception 'Hosting needs a manuscript ID pattern' using errcode = 'RR044';
		end if;
		if (select count(*) from public._venue_cover(_venue)) < 2 then
			raise exception 'Hosting needs two people who could each handle a paper the other cannot' using errcode = 'RR045';
		end if;
	end if;
	update public.venues set hosts_reviews = _hosts where id = _venue;
end;
$function$;

alter function public.set_venue_hosts_reviews (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.set_venue_hosts_reviews (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_hosts_reviews (uuid, boolean) to authenticated;

create or replace function public.create_submission (
	_venue uuid,
	_external_id text,
	_previous_id text,
	_previous uuid,
	_submission_type uuid,
	_authors uuid[],
	_payments integer[],
	_title text,
	_expertise text,
	_note text,
	_purpose text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_currency uuid;
	_cost integer;
	_transactions uuid[] := array[]::uuid[];
	_i integer;
	_author uuid;
	_payment integer;
	_txn_id uuid;
	_token_ids uuid[];
	_submission_id uuid;
	_editor_role uuid;
	_editor uuid;
begin
	-- Identify and require an authenticated caller (the submitter).
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	-- Every author must have a corresponding payment, and there must be one.
	if cardinality(_authors) <> cardinality(_payments) then
		raise exception 'Authors and payments must align';
	end if;
	if cardinality(_authors) = 0 then
		raise exception 'A submission needs at least one author';
	end if;

	-- Only a listed author may create a submission, unless the caller is a venue
	-- admin adding one manually. RR009 surfaces the specific message.
	if not (_caller = any(_authors) or public.isadmin(_venue)) then
		raise exception 'Only a listed author or a venue admin can create a submission'
			using errcode = 'RR009';
	end if;

	-- No author may be listed twice. The loop below indexes _authors positionally,
	-- so a repeat would be charged twice for one manuscript.
	if cardinality(_authors) <> (select count(distinct a) from unnest(_authors) a) then
		raise exception 'A submission cannot list the same author more than once'
			using errcode = 'RR008';
	end if;

	-- The type must belong to this venue, and the charges must add up to its cost.
	select submission_cost into _cost
	from public.submission_types
	where id = _submission_type and venue = _venue;
	if _cost is null then
		raise exception 'Submission type not found for this venue';
	end if;
	-- sum() ignores NULLs and returns NULL over an empty set; the loop below reads
	-- a NULL payment as 0, so coalesce here to agree with it. Payment-free venues
	-- have zero-cost types and zero payments, so this holds as 0 = 0.
	if coalesce((select sum(p) from unnest(_payments) p), 0) <> _cost then
		raise exception 'Author payments must add up to the submission cost of %', _cost
			using errcode = 'RR007';
	end if;

	-- Charges are denominated in the venue's currency.
	select currency into _currency from public.venues where id = _venue;
	if _currency is null then
		raise exception 'Venue not found';
	end if;

	-- A venue that hosts reviewing takes papers through its own form, not records of papers
	-- submitted somewhere else.
	if (select hosts_reviews from public.venues where id = _venue) then
		raise exception 'This venue reviews papers here' using errcode = 'RR046';
	end if;

	-- Build the parallel transactions[] array, one entry per author.
	for _i in 1 .. cardinality(_authors) loop
		_author := _authors[_i];
		_payment := _payments[_i];

		-- A non-paying co-author (zero charge) gets a placeholder, not a
		-- transaction — there is nothing to collect from them.
		if coalesce(_payment, 0) = 0 then
			_transactions := _transactions || '00000000-0000-0000-0000-000000000000'::uuid;
			continue;
		end if;

		-- Record this author's charge as a proposed scholar->venue payment.
		insert into public.transactions (
			creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_caller, _author, null, null, _venue,
			array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_payment]),
			_currency, _purpose, 'proposed'
		) returning id into _txn_id;

		-- Attribute this author's token movement to this author's charge. Set inside
		-- the loop, not once for the function: each author is a separate transaction,
		-- and one GUC for the whole call would file every movement under the last id.
		perform set_config('app.txn', _txn_id::text, true);

		-- The submitter's own charge is settled now: move their tokens to the
		-- venue and approve the transaction. Co-authors approve theirs later.
		if _author = _caller then
			-- Take exactly _payment of the submitter's tokens under lock and move
			-- them to the venue. Can't pay? Abort the whole submission (everything
			-- rolls back); RR003 surfaces the specific "insufficient tokens" message.
			_token_ids := public._move_tokens(
				_currency, _caller, null, null, _venue,
				_payment, 'You do not have enough tokens to pay your submission charge'
			);
			update public.transactions set status = 'approved', tokens = _token_ids where id = _txn_id;
		end if;

		perform set_config('app.txn', '', true);

		_transactions := _transactions || _txn_id;
	end loop;

	-- Insert the submission with the three aligned arrays. The equal-cardinality
	-- CHECK constraints hold because we appended exactly one entry per author.
	insert into public.submissions (
		venue, externalid, previousid, previous, submission_type,
		authors, payments, transactions, title, expertise, note
	) values (
		_venue, _external_id, _previous_id, _previous, _submission_type,
		_authors, _payments, _transactions, coalesce(_title, ''), _expertise, _note
	) returning id into _submission_id;

	-- The charges were made before the submission existed, so they are linked to it now.
	update public.transactions set submission = _submission_id where id = any (_transactions);

	-- Seat the venue's editor, when public._choose_editor names one: its default editor, or
	-- the only editor who could take this submission. Otherwise nobody is seated, and the
	-- caller notifies the candidates instead.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_venue, _authors, _submission_id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_venue, _submission_id, _editor, _editor_role, false, true);
	end if;

	-- Return the new submission id, and who is editing it. A null editor is the
	-- caller's cue to send the "this submission needs an editor" notice instead of
	-- the "you were assigned one" notice.
	return jsonb_build_object('submission_id', _submission_id, 'editor', _editor);
end;
$function$;
