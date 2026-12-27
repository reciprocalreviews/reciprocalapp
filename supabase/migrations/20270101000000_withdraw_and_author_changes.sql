-- Authors can withdraw a paper reviewed here, and ask its editor to change who is listed as having
-- written it (#59, #291).

--------------------------------------
-- Schema
--
-- Changes to who wrote a paper after it was submitted (#59, #291). An author proposes a new list
-- with a reason, and an editor approves or declines it. Each row keeps the list before and after,
-- so together they are the log of every change an editor allowed.
create type public.author_change_status as enum('proposed', 'approved', 'declined', 'cancelled');

alter type public.author_change_status OWNER to "postgres";

-- Not audited (audit_log.sql) or published to supabase_realtime, like submission_people: the lists
-- hold contact details, which must be deletable.
create table if not exists public.author_change_requests (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	-- An author, or the editor who removed someone who says they did not write it
	proposer uuid default null references public.scholars (id) on delete set null,
	reason text not null default '' constraint author_change_requests_reason_check check (char_length(reason)<=2000),
	-- Everyone listed, in order: { id, scholar, name, email, affiliation }, where id is their row
	-- in submission_people, which someone the request adds has only once it is approved.
	previous jsonb not null,
	people jsonb not null,
	status public.author_change_status not null default 'proposed',
	decider uuid default null references public.scholars (id) on delete set null,
	response text not null default '' constraint author_change_requests_response_check check (char_length(response)<=2000),
	created_at timestamptz not null default now(),
	decided_at timestamptz default null
);

-- One at a time, so that an editor never weighs a change against another that is still open.
create unique index author_change_requests_open_index on public.author_change_requests using btree (submission)
where
	status='proposed';

create index author_change_requests_submission_index on public.author_change_requests using btree (submission, created_at);

create index author_change_requests_proposer_index on public.author_change_requests using btree (proposer);

create index author_change_requests_decider_index on public.author_change_requests using btree (decider);

alter table public.author_change_requests OWNER to postgres;

alter table public.author_change_requests ENABLE row LEVEL SECURITY;

-- Reached only through the functions below.
revoke all on table public.author_change_requests
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Lists
-- _author_list: a paper's authors now, as a request records them.
create or replace function public._author_list (_submission uuid) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(jsonb_build_object(
		'id', p.id, 'scholar', p.scholar, 'name', p.name, 'email', p.email, 'affiliation', p.affiliation
	) order by p.position), '[]'::jsonb)
	from public.submission_people p
	where p.submission = _submission;
$$;

alter function public._author_list (uuid) OWNER to "postgres";

revoke
execute on function public._author_list (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _without_contact: a recorded list with one person's details blanked, for erasure. They are known
-- by address, by account, or by the entry their account was later linked to.
create or replace function public._without_contact (_people jsonb, _scholar uuid, _email text) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(
		case when lower(p.value ->> 'email') = lower(_email)
			or p.value ->> 'scholar' = _scholar::text
			or exists (
				select from public.submission_people e
				where e.scholar = _scholar and e.id::text = p.value ->> 'id'
			)
		then p.value || jsonb_build_object('name', '', 'email', null, 'affiliation', '')
		else p.value end
		order by p.ordinality
	), '[]'::jsonb)
	from jsonb_array_elements(_people) with ordinality as p;
$$;

alter function public._without_contact (jsonb, uuid, text) OWNER to "postgres";

revoke
execute on function public._without_contact (jsonb, uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- _checked_authors: a proposed list, matched to who is listed now and checked by the rules
-- submit_draft applies. Run when it is proposed and again when it is approved, because someone may
-- have linked their account in between: whoever they were listed as is now that account.
--
-- Payments never move, so nobody who was charged can be left out.
create or replace function public._checked_authors (_submission uuid, _people jsonb) returns jsonb language plpgsql security definer stable
set
	search_path='' as $$
declare
	_list jsonb;
begin
	if jsonb_typeof(_people) is distinct from 'array' or jsonb_array_length(_people) not between 1 and 100 then
		raise exception 'A paper lists between 1 and 100 authors' using errcode = 'RR051';
	end if;

	-- An entry is an account's by its scholar, and anyone else's by its row.
	select jsonb_agg(jsonb_build_object(
		'id', p.id,
		'scholar', coalesce(p.scholar, x.scholar),
		'name', case when coalesce(p.scholar, x.scholar) is null then coalesce(btrim(x.name), '') else '' end,
		'email', case when coalesce(p.scholar, x.scholar) is null then nullif(lower(btrim(x.email)), '') end,
		'affiliation', case when coalesce(p.scholar, x.scholar) is null then coalesce(btrim(x.affiliation), '') else '' end
	) order by x.ordinality)
	into _list
	from rows from (
		jsonb_to_recordset(_people) as (id uuid, scholar uuid, name text, email text, affiliation text)
	) with ordinality as x
	left join public.submission_people p on p.submission = _submission
		and case when x.scholar is null then p.id = x.id else p.scholar = x.scholar end;

	-- Someone whose details were erased stays as they are.
	if exists (
		select from jsonb_to_recordset(_list) as n (id uuid, scholar uuid, name text, email text, affiliation text)
		left join public.submission_people p on p.id = n.id
		where n.scholar is null
			and (n.name, n.email, n.affiliation) is distinct from (p.name, p.email, p.affiliation)
			and (
				n.name = ''
				or char_length(n.name) > 200
				or char_length(n.affiliation) > 300
				or char_length(n.email) > 320
				or coalesce(n.email, '') !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$'
			)
	) then
		raise exception 'An author without an account needs a name and an email address' using errcode = 'RR051';
	end if;
	if exists (
		select from jsonb_to_recordset(_list) as n (id uuid, scholar uuid, email text)
		group by coalesce(n.scholar::text, n.email, n.id::text)
		having count(*) > 1
	) then
		raise exception 'A submission cannot list the same author more than once' using errcode = 'RR008';
	end if;
	if not exists (select from jsonb_to_recordset(_list) as n (scholar uuid) where n.scholar is not null) then
		raise exception 'A paper needs an author with an account' using errcode = 'RR051';
	end if;
	if exists (
		select from public.submissions s, unnest(s.authors, s.payments) as a (scholar, payment)
		where s.id = _submission and a.payment > 0 and not exists (
			select from jsonb_to_recordset(_list) as n (scholar uuid) where n.scholar = a.scholar
		)
	) then
		raise exception 'An author who was charged for a paper stays on it' using errcode = 'RR057';
	end if;
	return _list;
end;
$$;

alter function public._checked_authors (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public._checked_authors (uuid, jsonb)
from
	public,
	anon,
	authenticated,
	service_role;

-- _apply_authors: make a checked list the paper's authors, and tell whoever it adds or removes.
-- Someone whose address changed is treated as somebody new: their old links stop working, and the
-- new address is emailed one. The caller has authorized this and holds the submission's lock.
create or replace function public._apply_authors (_submission uuid, _people jsonb, _proposer uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_v public.venues;
	_n record;
	_p public.submission_people;
	_person uuid;
	_added uuid[];
	_scholar uuid;
begin
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;

	-- Anyone who said they did not write it knows already.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorRemoved', sc.id, null, _v.id, coalesce(sc.email, p.email), null, null,
		jsonb_build_array(_s.title, _v.title)
	from public.submission_people p
	left join public.scholars sc on sc.id = p.scholar
	where p.submission = _submission
		and p.disowned_at is null
		and coalesce(sc.email, p.email) is not null
		and not exists (select from jsonb_to_recordset(_people) as n (id uuid) where n.id = p.id);
	delete from public.submission_people p
	where p.submission = _submission
		and not exists (select from jsonb_to_recordset(_people) as n (id uuid) where n.id = p.id);

	-- Out of the way of the positions about to be given: a list has at most 100.
	update public.submission_people set position = position + 1000 where submission = _submission;
	for _n in
		select x.*
		from rows from (
			jsonb_to_recordset(_people) as (id uuid, scholar uuid, name text, email text, affiliation text)
		) with ordinality as x (id, scholar, name, email, affiliation, place)
		order by x.place
	loop
		if _n.id is null then
			insert into public.submission_people (submission, position, scholar, name, email, affiliation)
			values (_submission, _n.place, _n.scholar, _n.name, _n.email, _n.affiliation)
			returning id into _person;
			if _n.scholar is null then
				perform public._invite_author(_person);
			end if;
		else
			select * into _p from public.submission_people where id = _n.id;
			update public.submission_people
			set position = _n.place, name = _n.name, email = _n.email, affiliation = _n.affiliation
			where id = _n.id;
			if _n.scholar is null and _n.email is distinct from _p.email then
				delete from public.author_invitations where person = _n.id;
				update public.submission_people set disowned_at = null where id = _n.id;
				perform public._invite_author(_n.id);
			end if;
		end if;
	end loop;

	-- The authors with accounts, whose charges keep their place beside them.
	select array_agg(n.scholar) into _added
	from jsonb_to_recordset(_people) as n (scholar uuid)
	where n.scholar is not null and not (n.scholar = any (_s.authors));
	_added := coalesce(_added, '{}');
	perform set_config('app.linking_author', 'on', true);
	update public.submissions s
	set (authors, payments, transactions) = (
		select
			coalesce(array_agg(a.scholar order by a.place), '{}') || _added,
			coalesce(array_agg(a.payment order by a.place), '{}') || array_fill(0, array[cardinality(_added)]),
			coalesce(array_agg(a.charge order by a.place), '{}')
				|| array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[cardinality(_added)])
		from unnest(_s.authors, _s.payments, _s.transactions) with ordinality as a (scholar, payment, charge, place)
		where a.scholar in (select n.scholar from jsonb_to_recordset(_people) as n (scholar uuid))
	)
	where s.id = _submission;
	perform set_config('app.linking_author', '', true);

	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorListed', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, coalesce(_v.slug, _v.id::text), _s.id::text,
			coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _proposer), 'One of its authors'),
			'', ''
		)
	from public.scholars sc
	where sc.id = any (_added) and sc.email is not null;
	foreach _scholar in array _added loop
		perform public._stop_handling(_submission, _scholar);
	end loop;
end;
$$;

alter function public._apply_authors (uuid, jsonb, uuid) OWNER to "postgres";

revoke
execute on function public._apply_authors (uuid, jsonb, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _tell_authors: email a paper's authors who have accounts, except one. Attributed to nobody.
create or replace function public._tell_authors (
	_submission uuid,
	_event text,
	_except uuid,
	_name text
) returns void language sql security definer
set
	search_path='' as $$
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select _event, sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text, _name)
	from public.submissions s
	join public.venues v on v.id = s.venue
	join public.scholars sc on sc.id = any (s.authors)
	where s.id = _submission and sc.id is distinct from _except and sc.email is not null;
$$;

alter function public._tell_authors (uuid, text, uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_authors (uuid, text, uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Reading
-- What was proposed for a paper and what came of it, for its authors and the people editing it. An
-- author is not told who decided, or who removed someone, since either names an editor.
create or replace function public.author_changes_for (_submission uuid) returns table (
	id uuid,
	proposer uuid,
	reason text,
	previous jsonb,
	people jsonb,
	status public.author_change_status,
	response text,
	created_at timestamptz,
	decided_at timestamptz
) language sql security definer stable
set
	search_path='' as $$
	select r.id,
		case when public._edits_submission(_submission) or exists (
			select from jsonb_to_recordset(r.previous) as p (scholar uuid) where p.scholar = r.proposer
		) then r.proposer end,
		r.reason, r.previous, r.people, r.status, r.response, r.created_at, r.decided_at
	from public.author_change_requests r
	where r.submission = _submission
		and (public.isAuthor(_submission) or public._edits_submission(_submission))
	order by r.created_at desc;
$$;

alter function public.author_changes_for (uuid) OWNER to "postgres";

revoke
execute on function public.author_changes_for (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.author_changes_for (uuid) to authenticated;

--------------------------------------
-- Proposing and deciding
-- _open_paper: lock a paper whose authors can still change, or refuse (RR058).
create or replace function public._open_paper (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions s
	where s.id = _submission and s.hosted and s.stage = 'submitted' and s.status = 'reviewing'
	for update;
	if not found then
		raise exception 'The authors of this paper can no longer change' using errcode = 'RR058';
	end if;
end;
$$;

alter function public._open_paper (uuid) OWNER to "postgres";

revoke
execute on function public._open_paper (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.propose_author_change (_submission uuid, _people jsonb, _reason text) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_previous jsonb;
	_list jsonb;
	_id uuid;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can propose a change to them' using errcode = '42501';
	end if;
	perform public._open_paper(_submission);
	if coalesce(btrim(_reason), '') = '' then
		raise exception 'A change to a paper''s authors needs a reason' using errcode = 'RR051';
	end if;
	if exists (
		select from public.author_change_requests r where r.submission = _submission and r.status = 'proposed'
	) then
		raise exception 'Another change is waiting for the editor' using errcode = 'RR059';
	end if;
	_previous := public._author_list(_submission);
	_list := public._checked_authors(_submission, _people);
	if _list = _previous then
		raise exception 'This is who is already listed' using errcode = 'RR051';
	end if;

	insert into public.author_change_requests (submission, proposer, reason, previous, people)
	values (_submission, _caller, btrim(_reason), _previous, _list)
	returning id into _id;
	perform public._tell_handlers(_submission, 'AuthorChangeRequested');
	-- So that a co-author can object before it is decided.
	perform public._tell_authors(
		_submission, 'AuthorChangeProposed', _caller,
		coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'A co-author')
	);
	return _id;
end;
$$;

alter function public.propose_author_change (uuid, jsonb, text) OWNER to "postgres";

revoke
execute on function public.propose_author_change (uuid, jsonb, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.propose_author_change (uuid, jsonb, text) to authenticated;

-- cancel_author_change: any of the paper's authors can take back an open request, which is how one
-- objects to it.
create or replace function public.cancel_author_change (_request uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	update public.author_change_requests r
	set status = 'cancelled', decided_at = now()
	where r.id = _request and r.status = 'proposed' and public.isAuthor(r.submission);
	if not found then
		raise exception 'There is no open request of yours here' using errcode = 'RR058';
	end if;
end;
$$;

alter function public.cancel_author_change (uuid) OWNER to "postgres";

revoke
execute on function public.cancel_author_change (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.cancel_author_change (uuid) to authenticated;

-- decide_author_change: an editor of the paper approves or declines a request. Never someone it
-- would make an author.
create or replace function public.decide_author_change (_request uuid, _approve boolean, _response text) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_r public.author_change_requests;
	_list jsonb;
begin
	select r.submission into _submission from public.author_change_requests r where r.id = _request;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can decide this' using errcode = '42501';
	end if;
	-- The paper before the request, as every other change to either takes them.
	perform public._open_paper(_submission);
	select * into _r from public.author_change_requests where id = _request for update;
	if _r.status <> 'proposed' then
		raise exception 'This request was already settled' using errcode = 'RR058';
	end if;
	if exists (select from jsonb_to_recordset(_r.people) as n (scholar uuid) where n.scholar = _caller) then
		raise exception 'This request would make you an author, so another editor must decide it' using errcode = '42501';
	end if;

	if _approve then
		_list := public._checked_authors(_submission, _r.people);
		_r.previous := public._author_list(_submission);
		perform public._apply_authors(_submission, _list, _r.proposer);
		-- As they are now, so that everyone it added is known by their row, which erasure needs.
		_list := public._author_list(_submission);
		perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
	else
		perform public._tell_authors(_submission, 'AuthorChangeDeclined', null, '');
	end if;
	update public.author_change_requests
	set status = case when _approve then 'approved'::public.author_change_status else 'declined' end,
		previous = _r.previous, people = coalesce(_list, _r.people),
		decider = _caller, decided_at = now(), response = coalesce(btrim(_response), '')
	where id = _request;
end;
$$;

alter function public.decide_author_change (uuid, boolean, text) OWNER to "postgres";

revoke
execute on function public.decide_author_change (uuid, boolean, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.decide_author_change (uuid, boolean, text) to authenticated;

-- settle_disowned: an editor answers someone who says they did not write a paper, by removing them,
-- which is logged like any other change, or by keeping them listed.
create or replace function public.settle_disowned (_person uuid, _remove boolean) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_previous jsonb;
	_list jsonb;
begin
	select p.submission into _submission from public.submission_people p where p.id = _person;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can settle this' using errcode = '42501';
	end if;
	perform public._open_paper(_submission);
	if not exists (select from public.submission_people where id = _person and disowned_at is not null) then
		raise exception 'This was already settled' using errcode = 'RR058';
	end if;
	if not _remove then
		update public.submission_people set disowned_at = null where id = _person;
		return;
	end if;
	_previous := public._author_list(_submission);
	select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb) into _list
	from jsonb_array_elements(_previous) with ordinality as p
	where p.value ->> 'id' <> _person::text;
	_list := public._checked_authors(_submission, _list);
	perform public._apply_authors(_submission, _list, null);
	insert into public.author_change_requests (submission, proposer, previous, people, status, decider, decided_at)
	values (_submission, _caller, _previous, public._author_list(_submission), 'approved', _caller, now());
	perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
end;
$$;

alter function public.settle_disowned (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.settle_disowned (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.settle_disowned (uuid, boolean) to authenticated;

--------------------------------------
-- Withdrawal shares its refunds with refund_submissions.
create or replace function public._refund_authors (
	_submission uuid,
	_by uuid,
	_purpose text,
	_reason text,
	_pay boolean
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_t public.transactions;
	_txn_id uuid;
	_token_ids uuid[];
	_currency uuid;
	_amount integer;
	_refunded jsonb := '{}'::jsonb;
begin
	select * into _s from public.submissions where id = _submission;
	for _t in
		select * from public.transactions t
		-- Only an author's own payment to this venue is returned.
		where t.id = any(_s.transactions) and t.status <> 'declined' and t.from_scholar = any(_s.authors)
		order by t.created_at
		for update
	loop
		_amount := 0;
		if _t.status = 'approved' and _t.to_venue = _s.venue and _t.amount > 0 then
			-- In the charge's currency, or in the one that replaced it if that was merged since
			-- (#35), at the merger's ratio.
			_currency := public._live_currency(_t.currency);
			_amount := public._live_amount(_t.currency, _t.amount);
			_txn_id := gen_random_uuid();
			if _pay then
				perform set_config('app.txn', _txn_id::text, true);
				_token_ids := public._move_tokens(
					_currency, null, _s.venue, _t.from_scholar, null,
					_amount, 'The venue''s reserve cannot cover this refund'
				);
			else
				_token_ids := array_fill(_t.tokens[1], array[_amount]);
			end if;
			insert into public.transactions (
				id, creator, from_scholar, from_venue, to_scholar, to_venue,
				tokens, currency, purpose, status, submission
			) values (
				_txn_id, _by, null, _s.venue, _t.from_scholar, null, _token_ids, _currency, _purpose,
				case when _pay then 'approved'::public.transaction_status else 'proposed' end, _submission
			);
			perform set_config('app.txn', '', true);
		elsif _t.status = 'proposed' then
			update public.transactions
			set status = 'declined', decliner = _by, decline_reason = _reason
			where id = _t.id;
		else
			continue;
		end if;
		_refunded := jsonb_set(
			_refunded, array[_t.from_scholar::text],
			to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0) + _amount)
		);
	end loop;
	return _refunded;
end;
$$;

alter function public._refund_authors (uuid, uuid, text, text, boolean) OWNER to "postgres";

revoke
execute on function public._refund_authors (uuid, uuid, text, text, boolean)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.refund_submissions (
	_venue uuid,
	_submissions uuid[],
	_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
	_path text;
	_purpose text;
	_refunded jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	select coalesce(v.slug, v.id::text) into _path from public.venues v where v.id = _venue;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		elsif _s.stage = 'withdrawn' then
			-- withdraw_submission has already returned its payments, or settled that they stay.
			_verdict := 'withdrawn';
		else
			_purpose := replace(
				replace(_purpose_template, '{title}', coalesce(nullif(btrim(_s.title), ''), _s.externalid)),
				'{id}', _s.externalid
			);
			-- Each submission settles in a subtransaction of its own, so that one the reserve
			-- cannot cover (RR003) is undone alone and marked short, and the rest carry on.
			begin
				-- Who to tell, and how much each got back.
				_refunded := public._refund_authors(
					_id, _caller, _purpose, 'The submission was withdrawn and its payments returned.', true
				);

				-- Money moved, or a charge they were asked to approve vanished: always told.
				insert into public.emails (event, scholar, sender, venue, email, args)
				select
					'SubmissionRefunded',
					sc.id,
					null,
					_venue,
					sc.email,
					jsonb_build_array(
						coalesce(nullif(btrim(_s.title), ''), 'a submission'),
						_s.externalid,
						r.value,
						_path
					)
				from jsonb_each_text(_refunded) r
				join public.scholars sc on sc.id = r.key::uuid
				where sc.email is not null;

				delete from public.conflicts where submissionid = _id;
				delete from public.submissions where id = _id;
				_verdict := 'refunded';
			exception when sqlstate 'RR003' then
				perform set_config('app.txn', '', true);
				_verdict := 'short';
			end;
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

create or replace function public.set_submissions_open_to_volunteers (_venue uuid, _submissions uuid[], _open boolean) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _open and _s.stage = 'withdrawn' then
			_verdict := 'withdrawn';
		elsif _open and _s.offers_closed and public._awaiting_payment(_id) then
			_verdict := 'unpaid';
		else
			update public.submissions set offers_closed = not _open where id = _id;
			_verdict := 'updated';
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

-- withdraw_submission: any of its authors takes a paper reviewed here out of review (#59, #291).
-- The record stays. Charges nobody has paid are declined, and nobody new is assigned
-- (review_waits_for_payment).
--
-- If nobody but its editor had been assigned, no work was done: what was paid goes back, the
-- editor's seat is released unpaid, and the paper is done. A reserve that cannot cover the refunds
-- leaves them proposed, for an admin to approve, rather than keeping the paper in review.
--
-- Otherwise the venue keeps the tokens to pay the people who did the work, and the paper stays
-- open until its editor closes it out.
--
-- Returns what became of what was paid: 'returned', 'waiting', 'kept' or, when nothing was,
-- 'none'. That tells an author whether anyone had been assigned, and never who or how many.
create or replace function public.withdraw_submission (_submission uuid) returns text language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_path text;
	_work boolean;
	_paid jsonb;
	_total integer;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was withdrawn.';
	_withdrawer text;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can withdraw it' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	if not _s.hosted or _s.stage <> 'submitted' or _s.status <> 'reviewing' then
		raise exception 'This paper can no longer be withdrawn' using errcode = 'RR058';
	end if;
	select * into _v from public.venues where id = _s.venue;
	_path := coalesce(_v.slug, _v.id::text);
	_withdrawer := coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'A co-author');

	-- An approval in progress finishes first, and counts; a later one is refused. A charge being
	-- paid is likewise either refunded or refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	_work := exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.completed or (a.approved and r.priority > 0))
	);
	select coalesce(jsonb_object_agg(t.from_scholar, public._live_amount(t.currency, t.amount)), '{}'::jsonb),
		coalesce(sum(t.amount), 0)
	into _paid, _total
	from public.transactions t
	where t.id = any (_s.transactions) and t.status = 'approved' and t.amount > 0;

	update public.submissions set stage = 'withdrawn', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	if _work then
		update public.transactions
		set status = 'declined', decliner = _caller, decline_reason = _reason
		where id = any (_s.transactions) and status = 'proposed';
		_tokens := 'kept';
		perform public._tell_handlers(_submission, 'WithdrawalToClose');
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) 'WithdrawnAssignment', sc.id, null::uuid, _v.id, sc.email, null, null,
			jsonb_build_array(_s.title, _v.title, _path, _submission::text)
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.scholars sc on sc.id = a.scholar
		where a.submission = _submission and a.approved and r.priority > 0 and sc.email is not null
			and not public._is_recused(_submission, a.scholar);
	else
		_purpose := 'Refund for withdrawn submission ' || _s.externalid;
		begin
			perform public._refund_authors(_submission, _caller, _purpose, _reason, true);
			_tokens := 'returned';
		exception when sqlstate 'RR003' then
			perform public._refund_authors(_submission, _caller, _purpose, _reason, false);
			_tokens := 'waiting';
			insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
			select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
				jsonb_build_array(_s.externalid, _v.title, _path)
			from public.scholars sc
			where sc.id = any (_v.admins) and sc.email is not null;
		end;
		-- Before the seat goes, so that it is the editor who is told.
		perform public._tell_handlers(_submission, 'WithdrawalClosed');
		delete from public.assignments a
		using public.roles r
		where a.submission = _submission and r.id = a.role and r.priority = 0 and a.approved;
		update public.submissions set status = 'done', completed_at = now() where id = _submission;
	end if;
	if _total = 0 then
		_tokens := 'none';
	end if;

	-- The other authors, with or without accounts, and what became of what each one paid.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'SubmissionWithdrawn', sc.id, null, _v.id, coalesce(sc.email, p.email), null, null,
		jsonb_build_array(
			_s.title, _v.title, _withdrawer, _path,
			case when sc.id is null then '' else _submission::text end,
			case when _tokens = 'returned' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'waiting' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'kept' then coalesce(_paid ->> sc.id::text, '') else '' end
		)
	from public.submission_people p
	left join public.scholars sc on sc.id = p.scholar
	where p.submission = _submission
		and p.scholar is distinct from _caller
		and p.disowned_at is null
		and coalesce(sc.email, p.email) is not null;

	return _tokens;
end;
$$;

alter function public.withdraw_submission (uuid) OWNER to "postgres";

revoke
execute on function public.withdraw_submission (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.withdraw_submission (uuid) to authenticated;

--------------------------------------
-- A withdrawn paper takes nobody new, and has no review to give thanks for.
create or replace function public.review_waits_for_payment () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if tg_table_name = 'submissions' then
		if new.stage = 'withdrawn' then
			raise exception 'The authors withdrew this submission' using errcode = 'RR056';
		end if;
		if public._awaiting_payment(new.id) then
			raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
		end if;
	elsif (select r.priority from public.roles r where r.id = new.role) = 0 then
		return new;
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'withdrawn' and s.status = 'reviewing'
	) then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif public._awaiting_payment(new.submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	end if;
	return new;
end;
$$;

create or replace function public.enforce_submission_author_edits () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_editor boolean := exists (
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = old.id
			and a.scholar = (select auth.uid())
			and a.approved = true
			and r.priority = 0
	);
begin
	-- A co-author linking their account (accept_authorship) or an editor approving a new author
	-- list (_apply_authors), which change nothing else. No client can set this.
	if current_setting('app.linking_author', true) = 'on' then
		return new;
	end if;
	-- Papers reviewed here are numbered by their venue, and submission_people lists their authors.
	if old.hosted and (
		new.externalid is distinct from old.externalid or new.authors is distinct from old.authors
	) then
		raise exception 'The manuscript ID and authors of a paper reviewed here cannot be edited'
			using errcode = 'RR053';
	end if;
	if (
		new.authors is distinct from old.authors
		or new.payments is distinct from old.payments
		or new.transactions is distinct from old.transactions
	) and not _editor then
		raise exception 'Only priority-0 assigned scholars may change the author list';
	end if;
	if new.submission_type is distinct from old.submission_type and not _editor then
		raise exception 'Only the submission''s editor may change its type';
	end if;
	if old.status = 'done' and not _editor and (
		new.externalid is distinct from old.externalid
		or new.previousid is distinct from old.previousid
		or new.previous is distinct from old.previous
		or new.title is distinct from old.title
		or new.expertise is distinct from old.expertise
		or new.note is distinct from old.note
	) then
		raise exception 'This submission is done, so only its editor can change it'
			using errcode = 'RR032';
	end if;
	if new.previous is not null and new.previous is distinct from old.previous and (
		new.previous = old.id
		or not exists (
			select 1 from public.submissions p where p.id = new.previous and p.venue = old.venue
		)
	) then
		raise exception 'A previous submission must be another submission at the same venue';
	end if;
	return new;
end;
$$;

drop policy "authors can propose thanks on done submissions" on public.thanks;

create policy "authors can propose thanks on done submissions" on public.thanks for INSERT to authenticated
with
	check (
		(
			author=(
				select
					auth.uid () as uid
			)
			and public.isAuthor (submission)
			and status='proposed'::public.thanks_status
			and exists (
				select
					1
				from
					public.submissions s
				where
					s.id=submission
					and s.status='done'::public.submission_status
					and s.stage is distinct from 'withdrawn'::public.submission_stage
			)
		)
	);

create or replace function public.propose_thanks (_submission uuid, _message text) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venue uuid;
	_status public.submission_status;
	_vet boolean;
	_id uuid;
	_new_status public.thanks_status;
	_existing_id uuid;
	_existing_status public.thanks_status;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The submission must exist, be done, and have the caller as an author.
	select venue, status into _venue, _status from public.submissions where id = _submission;
	if _venue is null then
		raise exception 'Submission not found';
	end if;
	if _status <> 'done' then
		raise exception 'You can only thank reviewers after the submission is done';
	end if;
	if exists (select from public.submissions where id = _submission and stage = 'withdrawn') then
		raise exception 'A withdrawn submission has no review to give thanks for' using errcode = 'RR056';
	end if;
	if not public.isAuthor(_submission) then
		raise exception 'Only an author of the submission can thank its reviewers';
	end if;

	-- Note content must be non-empty and bounded (mirrors the table constraint).
	if _message is null or char_length(btrim(_message)) = 0 then
		raise exception 'A thank-you note cannot be empty';
	end if;
	if char_length(_message) > 1000 then
		raise exception 'A thank-you note must be at most 1000 characters';
	end if;

	-- Does this venue vet notes before sharing them?
	select vet_thanks into _vet from public.venues where id = _venue;

	-- One note per author per submission. A pending or already-shared note can't
	-- be replaced; a previously declined note may be revised and resubmitted.
	select id, status into _existing_id, _existing_status
	from public.thanks where submission = _submission and author = _caller;

	if _existing_id is not null then
		if _existing_status <> 'declined' then
			raise exception 'You have already sent thanks for this submission';
		end if;
		update public.thanks
			set message = _message,
				status = case when _vet then 'proposed'::public.thanks_status else 'approved'::public.thanks_status end,
				approver = null,
				decline_reason = null,
				created_at = now()
			where id = _existing_id
			returning id, status into _id, _new_status;
	else
		insert into public.thanks (submission, venue, author, message, status)
		values (
			_submission, _venue, _caller, _message,
			case when _vet then 'proposed'::public.thanks_status else 'approved'::public.thanks_status end
		)
		returning id, status into _id, _new_status;
	end if;

	return jsonb_build_object(
		'thanks_id', _id, 'status', _new_status, 'venue', _venue, 'submission', _submission
	);
end;
$function$;

--------------------------------------
-- Someone added as an author stops handling the paper, as one who links their account does.
create or replace function public._stop_handling (_submission uuid, _scholar uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform public._hand_off_editor(_submission, _scholar);
	if exists (
		select from public.assignments a
		where a.submission = _submission and a.scholar = _scholar and a.approved
	) then
		perform public._tell_handlers(_submission, 'AuthorIsAssigned');
	end if;
end;
$$;

alter function public._stop_handling (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._stop_handling (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.accept_authorship (_token text) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_person uuid;
	_state text;
	_p public.submission_people;
	_s public.submissions;
	_path text;
	_result jsonb;
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	select i.person into _person from public._invited_person(_token) i;
	select * into _p from public.submission_people where id = _person for update;
	-- Read again now that nobody else can answer it.
	select i.state into _state from public._invited_person(_token) i;
	select * into _s from public.submissions where id = _p.submission for update;
	select coalesce(v.slug, v.id::text) into _path from public.venues v where v.id = _s.venue;
	_result := jsonb_build_object('state', 'linked', 'submission', _s.id, 'venue', _path);

	if _p.scholar = _caller and _state = 'linked' then
		return _result;
	end if;
	if _state <> 'open' then
		return jsonb_build_object('state', _state);
	end if;
	if _caller = any (_s.authors) then
		return jsonb_build_object('state', 'already');
	end if;

	-- Their account has their name and address, so the ones an author typed go.
	update public.submission_people
	set scholar = _caller, name = '', email = null, affiliation = ''
	where id = _p.id;
	perform set_config('app.linking_author', 'on', true);
	update public.submissions
	set authors = authors || _caller,
		payments = payments || 0,
		transactions = transactions || '00000000-0000-0000-0000-000000000000'::uuid
	where id = _s.id;
	perform set_config('app.linking_author', '', true);

	-- So that a link that reached the wrong person is noticed.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorLinked', sc.id, _caller, _s.venue, sc.email, null, null,
		jsonb_build_array(
			_s.title, _path, _s.id::text,
			coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'Someone'),
			coalesce((select c.orcid from public.scholars c where c.id = _caller), '')
		)
	from public.scholars sc
	where sc.id = _s.submitter and sc.id = any (_s.authors) and sc.email is not null;

	perform public._stop_handling(_s.id, _caller);
	return _result;
end;
$$;

--------------------------------------
-- Erasure and export cover the author lists that requests keep.
create or replace function public.forget_scholar (_scholar uuid) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_placeholder text := 'erased-' || _scholar || '@invalid';
	_emails int;
	_copied int;
	_audit int;
	_old_email text;
	-- How many ORCID mirror rows went with them. Always 0 or 1; reported because the
	-- receipt is what an erasure request is answered with.
	_orcid integer := 0;
begin
	if _scholar is null then
		raise exception 'forget_scholar requires a scholar id';
	end if;

	-- Captured BEFORE the scholars row below is scrubbed. Mail where this scholar was
	-- merely copied, or was the person replies went to, is reachable only by address:
	-- emails.cc and emails.reply_to hold addresses, and neither is matched by the
	-- scholar/sender scrub further down.
	select email into _old_email from public.scholars where id = _scholar;

	-- The identity behind the account. The row stays so the foreign keys hold, but
	-- nothing in it points at a person any more, and the credentials are destroyed
	-- so the account cannot be used again.
	update auth.users
	set
		email = _placeholder,
		phone = null,
		encrypted_password = null,
		raw_user_meta_data = '{}'::jsonb,
		raw_app_meta_data = '{}'::jsonb,
		confirmation_token = '',
		recovery_token = '',
		email_change = ''
	where id = _scholar;

	-- ORCID is the login identity; `status` is free text the scholar wrote about
	-- themselves and can name anyone.
	update public.scholars
	set
		name = null,
		email = null,
		orcid = null,
		-- Erasure destroys the identity, so it must destroy the privilege with it. A
		-- tombstone that is still a steward appears on the public /about list as
		-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
		-- last-steward guard on behalf of a uuid nobody can sign into — letting the
		-- last real steward be demoted while nobody is left who can act.
		steward = false,
		-- Emptied rather than nulled: `status` is NOT NULL. It is free text the
		-- scholar wrote about themselves and can name anyone, so it has to go.
		status = '',
		-- The same holds for what they said they can evaluate.
		topics = '',
		methods = '',
		available = false
	where id = _scholar;

	-- What they wrote when offering to review: free text, like the status, about a paper.
	-- The offers themselves stay, as the rest of their assignments do.
	delete from public.offer_expertise e using public.assignments a
	where e.assignment = a.id and a.scholar = _scholar;

	-- Papers they had begun and not submitted. Nobody else has ever seen them.
	delete from public.submission_drafts where creator = _scholar;

	-- Invitations to link this account, or sent to their address. The messages are attributed to
	-- nobody and hold a working link, so the pass over emails below would miss them.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where event in ('AuthorInvited', 'SubmissionWithdrawn', 'AuthorRemoved') and scholar is null and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

	-- Requests to change a paper's authors keep the list before and after: their entry in each goes,
	-- and so does the reason they wrote for any of their own.
	update public.author_change_requests r
	set
		previous = public._without_contact(r.previous, _scholar, _old_email),
		people = public._without_contact(r.people, _scholar, _old_email),
		reason = case when r.proposer = _scholar then '' else r.reason end
	where r.proposer = _scholar
		or r.previous <> public._without_contact(r.previous, _scholar, _old_email)
		or r.people <> public._without_contact(r.people, _scholar, _old_email);

	-- Where someone listed them as an author by address, before or without an account. The entry
	-- stays, blank, so that the other authors keep their order.
	if _old_email is not null then
		update public.submission_people
		set name = '', email = null, affiliation = ''
		where lower(email) = lower(_old_email);

		update public.submission_drafts d
		set people = (
			select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb)
			from jsonb_array_elements(d.people) with ordinality as p
			where lower(coalesce(p.value ->> 'email', '')) <> lower(_old_email)
		)
		where position(lower(_old_email) in lower(d.people::text)) > 0;
	end if;

	-- The verification email itself. It is attributed to NOBODY — null scholar, null sender,
	-- so that no branch of the emails SELECT policy matches it and the requester cannot read
	-- the token back out of `args` — which means the redaction pass below, keyed on exactly
	-- those two columns, has never touched it. An erased scholar's unverified candidate
	-- address therefore survived in `email`, and the raw verification URL in `args`,
	-- indefinitely. email_verifications.email_id is what makes it findable (#27).
	--
	-- Runs BEFORE the delete below, because it reads the row being deleted.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where
		id in (
			select email_id from public.email_verifications
			where scholar = _scholar and email_id is not null
		);

	-- A pending verification holds an address that was never even confirmed.
	delete from public.email_verifications where scholar = _scholar;

	-- The ORCID mirror: a cached copy of their name's worth of public record --
	-- affiliation, keywords, recent publications. A hard DELETE rather than a scrub,
	-- and the one table here that gets one, because it is DERIVED: nothing references
	-- it and it can be rebuilt by re-fetching, so there is no reason to keep a husk.
	--
	-- The foreign key is ON DELETE CASCADE and that is NOT enough on its own. Erasure
	-- anonymises the scholar row in place rather than deleting it, so no cascade ever
	-- fires -- the same reason email_verifications is deleted by hand above.
	--
	-- The scholars UPDATE below nulls `orcid`, which is what stops the row coming back:
	-- claim_orcid_refresh skips a scholar with no iD, and the edge function re-reads the
	-- iD before writing, so a batch claimed moments before this runs writes nothing.
	with dropped as (
		delete from public.orcid_profiles where scholar = _scholar returning 1
	) select count(*) into _orcid from dropped;

	-- Queued and sent mail carries the address and, in `args`, rendered values that
	-- can include their name. The row stays as evidence that a message was sent;
	-- its contents do not.
	update public.emails
	set
		email = _placeholder,
		subject = null,
		message = null,
		args = '[]'::jsonb,
		-- Mail addressed TO this scholar may also have copied others and named a third
		-- party as its reply address. Neither belongs to the erased scholar, but both are
		-- contents of a message whose contents are being destroyed.
		cc = null,
		reply_to = null
	where scholar = _scholar or sender = _scholar;
	get diagnostics _emails = row_count;

	-- Mail about SOMEBODY ELSE that merely copied this scholar, or that replied to them.
	-- The rest of the row belongs to other people and stays; only this scholar's address
	-- leaves it. Without this pass an erased address survived indefinitely in notices about
	-- other scholars — the exact thing erasure exists to prevent.
	if _old_email is not null then
		update public.emails
		set
			cc = nullif(array_remove(cc, _old_email), '{}'::text[]),
			-- One address, or several joined by commas (venue_reply_to): the others stay.
			reply_to = nullif(array_to_string(array(
				select u.address
				from unnest(string_to_array(reply_to, ', ')) with ordinality as u (address, position)
				where lower(u.address) <> lower(_old_email)
				order by u.position
			), ', '), '')
		where (cc is not null and _old_email = any (cc))
			or lower(_old_email) = any (string_to_array(lower(reply_to), ', '));
		get diagnostics _copied = row_count;

		-- A venue may have named their address as one of its own. With none left, its replies go
		-- back to its first admin.
		update public.venues
		set reply_emails = array(
			select u.address
			from unnest(reply_emails) with ordinality as u (address, position)
			where lower(u.address) <> lower(_old_email)
			order by u.position
		)
		where lower(_old_email) = any (string_to_array(lower(array_to_string(reply_emails, ',')), ','));
	else
		_copied := 0;
	end if;

	-- audit_log keeps WHOLE rows, so every edit this scholar's profile ever
	-- received contains their name and address. Scrub the payloads and the actor,
	-- leaving which table changed and when — the append-only guard permits exactly
	-- this much and nothing more.
	perform set_config('app.erasure', 'on', true);

	update public.audit_log
	set
		before = case when before is not null then '{}'::jsonb end,
		after = case when after is not null then '{}'::jsonb end
	where tbl = 'scholars' and row_id = _scholar;
	get diagnostics _audit = row_count;

	update public.audit_log set actor = null where actor = _scholar;

	-- token_events.actor is the only field here that names a person; the ownership
	-- columns are left untouched, because the ledger is reconstructed from them.
	update public.token_events set actor = null where actor = _scholar;

	perform set_config('app.erasure', '', true);

	insert into public.erasures (subject, completed_at)
	values (_scholar, now())
	on conflict (subject) do update set completed_at = now();

	return jsonb_build_object(
		'scholar', _scholar,
		'emails_scrubbed', _emails,
		-- Reported separately from emails_scrubbed: these rows were not scrubbed, only
		-- de-addressed, and the receipt should not imply that mail about other people was
		-- emptied out.
		'emails_uncopied', _copied,
		'audit_payloads_scrubbed', _audit,
		'orcid_profile_deleted', _orcid
	);
end;
$$;

create or replace function public.export_scholar_data (_scholar uuid default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
	_target_email text;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only export your own data' using errcode = 'RR006';
	end if;

	-- Resolved once rather than per row: emails.cc holds addresses, not ids.
	select email into _target_email from public.scholars s where s.id = _target;

	return jsonb_build_object(
		'exported_at', now(),
		'scholar', (select to_jsonb(s) from public.scholars s where s.id = _target),
		'volunteering', (select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb) from public.volunteers v where v.scholarid = _target),
		'submissions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.submissions x where _target = any (x.authors)),
		-- Only their writer may read drafts, so an export a steward runs for someone gets null.
		'submission_drafts', case when _target = _caller then
			(select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) from public.submission_drafts d where d.creator = _target) end,
		-- Their own entry on each paper, not their co-authors' addresses.
		'authorship', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.submission_people p
			where p.scholar = _target or lower(p.email) = lower(_target_email)),
		'submission_answers', (select coalesce(jsonb_agg(to_jsonb(w)), '[]'::jsonb)
			from public.submission_answers w join public.submissions x on x.id = w.submission where _target = any (x.authors)),
		-- Not the author lists, which hold their co-authors' addresses.
		'author_change_requests', (select coalesce(jsonb_agg(to_jsonb(q) - 'people' - 'previous' - 'decider'), '[]'::jsonb)
			from public.author_change_requests q where q.proposer = _target),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		-- What they said they could evaluate when offering, kept apart from the assignment.
		'offer_expertise', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.offer_expertise e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		'conflicts', (select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) from public.conflicts c where c.scholarid = _target),
		'supported_proposals', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.supporters p where p.scholarid = _target),
		'thanks_written', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.thanks t where t.author = _target),
		'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.seq), '[]'::jsonb) from public.transactions t
			where t.creator = _target or t.from_scholar = _target or t.to_scholar = _target),
		'tokens_held', (select coalesce(jsonb_object_agg(currency, n), '{}'::jsonb)
			from (select currency, count(*) as n from public.tokens where scholar = _target group by currency) c),
		-- The ledger makes this possible for the first time: before token_events
		-- there was no record of where a scholar's tokens had been.
		'token_history', (select coalesce(jsonb_agg(to_jsonb(e) order by e.seq), '[]'::jsonb)
			from public.token_events e where e.scholar = _target or e.prev_scholar = _target),
		-- Addressed to them, or copied on it. `m.scholar` names only the To recipient, so
		-- before the cc branch a scholar's own export said nothing about notices they
		-- actually received. SECURITY DEFINER, so this scan is not limited by the emails
		-- SELECT policy — which is what lets it report mail the scholar received but cannot
		-- read the row for. Still only the event and the time: the export says what
		-- arrived, not what it said.
		'emails_received', (select coalesce(jsonb_agg(jsonb_build_object('event', m.event, 'time_sent', m.time_sent)), '[]'::jsonb)
			from public.emails m
			where m.scholar = _target
				or (_target_email is not null and m.cc is not null and _target_email = any (m.cc))),
		-- Which notices they have silenced. Small, but it is a preference they set, and so
		-- part of what the platform holds about them.
		'notification_settings', (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb)
			from public.notification_settings n where n.scholar = _target),
		-- The ORCID mirror. Arguably redundant -- it is a copy of their own public ORCID
		-- record, which they can get from ORCID -- but the promise is everything the
		-- platform holds about them, the platform holds this, and an export that quietly
		-- omitted a section their profile page displays would be a broken promise found
		-- by whoever compared the two.
		'orcid_profile', (select to_jsonb(p) from public.orcid_profiles p where p.scholar = _target)
	);
end;
$$;
