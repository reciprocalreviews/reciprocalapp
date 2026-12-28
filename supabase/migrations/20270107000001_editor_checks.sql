-- Checking a paper before it is reviewed, and returning it to its authors (#59, #295).

-- What an editor does with a paper reviewed here before anyone is asked to review it (#59, #295):
-- check it against the venue's list, and pass it or return it to its authors with a letter. They
-- correct it and send it back, as the same paper, at no further charge.
--
-- submission_checks and submission_letters are deliberately NOT audited (audit_log.sql) and NOT
-- published to supabase_realtime: a letter is between a paper's editors and its authors.
create table if not exists public.venue_check_items (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	-- What to check, such as whether the paper is anonymous
	item text not null constraint venue_check_items_item_check check (char_length(btrim(item)) between 1 and 500),
	-- The presentation order; lower rank is shown first
	rank integer not null constraint venue_check_items_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	constraint venue_check_items_venue_rank_unique unique (venueid, rank)
);

-- Where a paper's check stands. A paper without a row has not been touched since it was submitted.
create table if not exists public.submission_checks (
	submission uuid not null primary key references public.submissions (id) on delete cascade,
	-- The items an editor has ticked. One deleted since is ignored.
	ticked uuid[] not null default '{}'::uuid[],
	checked_at timestamp with time zone default null,
	checker uuid default null references public.scholars (id) on delete set null,
	-- Counts the authors' saves while the paper is returned, so that two of them can't overwrite
	-- each other
	revision integer not null default 1
);

create index submission_checks_checker_index on public.submission_checks using btree (checker);

create type public.submission_letter_kind as enum('returned', 'rejected');

alter type public.submission_letter_kind OWNER to "postgres";

create table if not exists public.submission_letters (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	kind public.submission_letter_kind not null,
	-- Markdown
	body text not null constraint submission_letters_body_check check (char_length(btrim(body)) between 1 and 20000),
	-- Which editor wrote it, for the other editors. Authors are not told.
	writer uuid default null references public.scholars (id) on delete set null,
	created_at timestamp with time zone not null default now()
);

create index submission_letters_submission_index on public.submission_letters using btree (submission);

create index submission_letters_writer_index on public.submission_letters using btree (writer);

alter table public.venue_check_items OWNER to postgres;

alter table public.submission_checks OWNER to postgres;

alter table public.submission_letters OWNER to postgres;

alter table public.venue_check_items ENABLE row LEVEL SECURITY;

alter table public.submission_checks ENABLE row LEVEL SECURITY;

alter table public.submission_letters ENABLE row LEVEL SECURITY;

revoke all on table public.venue_check_items
from
	anon,
	authenticated,
	service_role;

-- Read and written only through the functions below.
revoke all on table public.submission_checks
from
	anon,
	authenticated,
	service_role;

revoke all on table public.submission_letters
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.venue_check_items to authenticated;

grant
update (item, rank) on table public.venue_check_items to authenticated;

-- Not everyone: what a venue looks for before review is its editors' business.
create policy "admins and editors can view check items" on public.venue_check_items for
select
	to authenticated using (
		public.isAdmin (venueid)
		or public.isPriorityZero (venueid)
	);

create policy "only admins can create check items" on public.venue_check_items for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update check items" on public.venue_check_items
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete check items" on public.venue_check_items for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table venue_check_items;

create or replace trigger venue_check_items_audit
after insert or update or delete on public.venue_check_items for each row
execute function public.log_audit_event ();

-- Whether a paper reviewed here is still in review and no editor has passed its check
-- (editor_checks.sql).
create or replace function public._awaiting_check (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.stage <> 'checked' and s.status = 'reviewing'
	);
$$;

alter function public._awaiting_check (uuid) OWNER to "postgres";

revoke
execute on function public._awaiting_check (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _check_complete: refuse a paper that lacks an answer or a file its venue requires (RR051). For a
-- draft being submitted, or a returned paper being sent back.
create or replace function public._check_complete (
	_venue uuid,
	_answers jsonb,
	_draft uuid,
	_submission uuid
) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	-- A choice whose options have changed since it was answered needs answering again.
	if exists (
		select from public.submission_questions q
		where q.venueid = _venue and q.required and not public._is_answer(q, _answers ->> q.id::text)
	) then
		raise exception 'The venue''s questions need answers' using errcode = 'RR051';
	end if;
	-- An upload that has not finished is not a file yet.
	if exists (
		select from public.venue_file_kinds k
		where k.venueid = _venue and k.required and not k.retired and not exists (
			select from public.submission_files f
			where (f.draft = _draft or f.submission = _submission)
				and f.kind = k.id and f.state = 'ready' and not f.alternative
		)
	) then
		raise exception 'The venue needs files that it takes' using errcode = 'RR051';
	end if;
end;
$function$;

alter function public._check_complete (uuid, jsonb, uuid, uuid) OWNER to "postgres";

revoke
execute on function public._check_complete (uuid, jsonb, uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _save_answers: keep the answers that would do, with each question's wording and audience as they
-- are now.
create or replace function public._save_answers (_submission uuid, _answers jsonb) returns void language sql security definer
set
	search_path='' as $$
	insert into public.submission_answers (submission, question, kind, prompt, answer, audience, rank)
	select s.id, q.id, q.kind, q.prompt, _answers ->> q.id::text, q.audience, q.rank
	from public.submissions s
	join public.submission_questions q on q.venueid = s.venue
	where s.id = _submission and public._is_answer(q, _answers ->> q.id::text);
$$;

alter function public._save_answers (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public._save_answers (uuid, jsonb)
from
	public,
	anon,
	authenticated,
	service_role;

-- Where a paper's check stands. Its editors see everything; its authors see only the revision,
-- which their corrections are saved against. No row for anyone else.
create or replace function public.paper_check (_submission uuid) returns table (
	revision integer,
	ticked uuid[],
	checked_at timestamp with time zone,
	checker uuid
) language sql security definer stable
set
	search_path='' as $$
	select coalesce(c.revision, 1),
		case when e.edits then coalesce(c.ticked, '{}') end,
		case when e.edits then c.checked_at end,
		case when e.edits then c.checker end
	from public.submissions s
	cross join (select public._edits_submission(_submission) as edits) e
	left join public.submission_checks c on c.submission = s.id
	where s.id = _submission and s.hosted and (e.edits or public.isAuthor(_submission));
$$;

alter function public.paper_check (uuid) OWNER to "postgres";

revoke
execute on function public.paper_check (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_check (uuid) to authenticated;

-- The letters about a paper, latest first, for its authors and the people editing it. Only the
-- latter learn who wrote one.
create or replace function public.paper_letters (_submission uuid) returns table (
	id uuid,
	kind public.submission_letter_kind,
	body text,
	writer uuid,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.kind, l.body, case when e.edits then l.writer end, l.created_at
	from public.submission_letters l
	cross join (select public._edits_submission(_submission) as edits) e
	where l.submission = _submission and (e.edits or public.isAuthor(_submission))
	order by l.created_at desc;
$$;

alter function public.paper_letters (uuid) OWNER to "postgres";

revoke
execute on function public.paper_letters (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_letters (uuid) to authenticated;

-- _paper_at_stage: lock a paper that is at one of these stages, or refuse (RR070).
create or replace function public._paper_at_stage (_submission uuid, _stages public.submission_stage[]) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions s
	where s.id = _submission and s.hosted and s.stage = any (_stages) and s.status = 'reviewing'
	for update;
	if not found then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
end;
$$;

alter function public._paper_at_stage (uuid, public.submission_stage[]) OWNER to "postgres";

revoke
execute on function public._paper_at_stage (uuid, public.submission_stage[])
from
	public,
	anon,
	authenticated,
	service_role;

-- Tick or untick one item. One at a time, so that two editors checking a paper don't undo each
-- other.
create or replace function public.tick_check_item (_submission uuid, _item uuid, _ticked boolean) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can check it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted']::public.submission_stage[]);
	if not exists (
		select from public.venue_check_items i
		join public.submissions s on s.venue = i.venueid
		where i.id = _item and s.id = _submission
	) then
		raise exception 'That is not on this venue''s list' using errcode = 'RR070';
	end if;
	insert into public.submission_checks as c (submission, ticked)
	values (_submission, case when _ticked then array[_item] else '{}'::uuid[] end)
	on conflict (submission) do update
	set ticked = array_remove(c.ticked, _item) || excluded.ticked;
end;
$$;

alter function public.tick_check_item (uuid, uuid, boolean) OWNER to "postgres";

revoke
execute on function public.tick_check_item (uuid, uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.tick_check_item (uuid, uuid, boolean) to authenticated;

-- pass_check: people can be asked to review the paper from here on. Items left unticked don't stop
-- it; the page asks about them.
create or replace function public.pass_check (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can check it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted']::public.submission_stage[]);
	update public.submissions set stage = 'checked' where id = _submission;
	insert into public.submission_checks (submission, checked_at, checker)
	values (_submission, now(), (select auth.uid()))
	on conflict (submission) do update
	set checked_at = excluded.checked_at, checker = excluded.checker;
end;
$$;

alter function public.pass_check (uuid) OWNER to "postgres";

revoke
execute on function public.pass_check (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.pass_check (uuid) to authenticated;

-- return_submission: send a paper back to its authors with a letter saying what to correct. It
-- closes to volunteers and has to be checked again. Refused once anyone below the top role is
-- assigned (RR071), because by then it needs a decision.
create or replace function public.return_submission (_submission uuid, _letter text) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can return it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'checked']::public.submission_stage[]);
	-- An approval in progress finishes first, and counts; a later one is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Returning a paper needs a letter to its authors' using errcode = 'RR051';
	end if;

	insert into public.submission_letters (submission, kind, body, writer)
	values (_submission, 'returned', btrim(_letter, E' \t\n\r'), (select auth.uid()));
	update public.submissions set stage = 'returned', offers_closed = true where id = _submission;
	update public.submission_checks set checked_at = null, checker = null where submission = _submission;
	perform public._tell_authors(_submission, 'PaperReturned', null, '');
end;
$$;

alter function public.return_submission (uuid, text) OWNER to "postgres";

revoke
execute on function public.return_submission (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.return_submission (uuid, text) to authenticated;

-- save_corrections: any author's changes to a returned paper. Everything but who wrote it, which an
-- editor approves (author_changes.sql), and its type, which set its price. Files are added as new
-- versions. Takes the revision the author was looking at, and returns the next.
create or replace function public.save_corrections (
	_submission uuid,
	_revision integer,
	_title text,
	_abstract text,
	_expertise text,
	_note text,
	_answers jsonb
) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_current integer;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can correct it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['returned']::public.submission_stage[]);
	insert into public.submission_checks (submission) values (_submission) on conflict (submission) do nothing;
	select c.revision into _current from public.submission_checks c where c.submission = _submission;
	if _current is distinct from _revision then
		raise exception 'This paper was changed somewhere else' using errcode = 'RR050';
	end if;
	if coalesce(btrim(_title, E' \t\n\r'), '') = '' or coalesce(btrim(_abstract, E' \t\n\r'), '') = '' then
		raise exception 'A submission needs a title and an abstract' using errcode = 'RR051';
	end if;

	update public.submissions
	set title = btrim(_title), abstract = btrim(_abstract),
		expertise = nullif(btrim(_expertise), ''), note = nullif(btrim(_note), '')
	where id = _submission;
	-- Answers to questions the venue has since deleted stay as they were given.
	delete from public.submission_answers w
	using public.submission_questions q
	where w.submission = _submission and q.id = w.question;
	perform public._save_answers(_submission, coalesce(_answers, '{}'::jsonb));
	update public.submission_checks set revision = _current + 1 where submission = _submission;
	return _current + 1;
end;
$$;

alter function public.save_corrections (uuid, integer, text, text, text, text, jsonb) OWNER to "postgres";

revoke
execute on function public.save_corrections (uuid, integer, text, text, text, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_corrections (uuid, integer, text, text, text, text, jsonb) to authenticated;

-- send_back: return a corrected paper to its editor, who checks it again. Needs what submitting it
-- did (_check_complete).
create or replace function public.send_back (_submission uuid, _revision integer) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can send it back' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['returned']::public.submission_stage[]);
	if coalesce((select c.revision from public.submission_checks c where c.submission = _submission), 1) <> _revision then
		raise exception 'This paper was changed somewhere else' using errcode = 'RR050';
	end if;
	perform public._check_complete(
		(select s.venue from public.submissions s where s.id = _submission),
		(select coalesce(jsonb_object_agg(w.question, w.answer), '{}'::jsonb)
			from public.submission_answers w where w.submission = _submission and w.question is not null),
		null, _submission
	);
	update public.submissions set stage = 'submitted' where id = _submission;
	perform public._tell_handlers(_submission, 'PaperSentBack');
end;
$$;

alter function public.send_back (uuid, integer) OWNER to "postgres";

revoke
execute on function public.send_back (uuid, integer)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_back (uuid, integer) to authenticated;

-- submit_draft: turn a draft into a paper under review. Everything the draft left unchecked is
-- checked here, the paper is numbered, the authors are charged, its editor is assigned, and the
-- draft is deleted: all of it or none of it.
--
-- Takes the revision the author was looking at, so what they submit is what they saw.
create or replace function public.submit_draft (_draft uuid, _revision integer) returns jsonb language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_d public.submission_drafts;
	_v public.venues;
	_cost integer;
	_authors uuid[];
	_payments integer[];
	_externalid text;
	_transactions uuid[];
	_submission uuid;
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	select * into _d from public.submission_drafts where id = _draft and creator = _caller for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _d.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;

	select * into _v from public.venues where id = _d.venue;
	if public.isVenueInactive(_v.id) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;
	if not _v.hosts_reviews then
		raise exception 'This venue does not review papers here' using errcode = 'RR047';
	end if;

	select submission_cost into _cost
	from public.submission_types where id = _d.submission_type and venue = _v.id;
	if _cost is null or btrim(_d.title) = '' or btrim(_d.abstract) = '' then
		raise exception 'A submission needs a type, a title and an abstract' using errcode = 'RR051';
	end if;
	if _d.previous is not null and not exists (
		select from public.submissions s
		where s.id = _d.previous and s.venue = _v.id and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here' using errcode = 'RR051';
	end if;

	-- Everyone without an account is emailed, at an address the submitter typed, so the list is
	-- bounded.
	if jsonb_array_length(_d.people) > 100 then
		raise exception 'A paper lists at most 100 authors' using errcode = 'RR051';
	end if;

	-- Who wrote it, and who pays. Only someone with an account can be charged.
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, name text, email text, affiliation text, payment integer)
		where p.scholar is null and (
			coalesce(btrim(p.name), '') = ''
			or char_length(p.name) > 200
			or char_length(p.affiliation) > 300
			or char_length(p.email) > 320
			or coalesce(btrim(p.email), '') !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$'
		)
	) then
		raise exception 'An author without an account needs a name and an email address' using errcode = 'RR051';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, email text)
		group by coalesce(p.scholar::text, lower(btrim(p.email)))
		having count(*) > 1
	) then
		raise exception 'A submission cannot list the same author more than once' using errcode = 'RR008';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, payment integer)
		where p.payment < 0 or (p.scholar is null and coalesce(p.payment, 0) <> 0)
	) then
		raise exception 'Only an author with an account can pay' using errcode = 'RR007';
	end if;
	select array_agg(p.scholar order by p.ordinality), array_agg(coalesce(p.payment, 0) order by p.ordinality)
	into _authors, _payments
	from rows from (jsonb_to_recordset(_d.people) as (scholar uuid, payment integer)) with ordinality as p
	where p.scholar is not null;
	if _authors is null or not (_caller = any (_authors)) then
		raise exception 'Only one of its authors can submit a paper' using errcode = 'RR009';
	end if;
	if (select sum(x) from unnest(_payments) x) <> _cost then
		raise exception 'Author payments must add up to the submission cost of %', _cost using errcode = 'RR007';
	end if;

	perform public._check_complete(_v.id, _d.answers, _draft, null);
	-- What the venue takes may have changed since a file was uploaded.
	if exists (
		select from public.submission_files f
		join public.venue_file_kinds k on k.id = f.kind
		where f.draft = _draft and f.state = 'ready' and not public._takes_file(k, f.format, f.size, f.alternative)
	) then
		raise exception 'The venue needs files that it takes' using errcode = 'RR051';
	end if;
	if _v.pdf_reports = 'acknowledge' and exists (
		select from public.submission_files f
		where f.draft = _draft and f.state = 'ready' and f.format = 'pdf' and f.acknowledged_at is null
	) then
		raise exception 'The reports on the PDFs have not been read' using errcode = 'RR067';
	end if;

	_externalid := public._next_manuscript_id(_v.id, _d.previous);
	_transactions := public._charge_authors(
		_caller, _v.id, _v.currency, _authors, _payments, 'Payment for submission ' || _externalid
	);

	-- Closed to volunteers, so that nobody reads the abstract before an editor has seen it.
	insert into public.submissions (
		venue, externalid, previousid, previous, submission_type,
		authors, payments, transactions, title, abstract, expertise, note,
		hosted, stage, submitter, offers_closed
	) values (
		_v.id, _externalid, (select s.externalid from public.submissions s where s.id = _d.previous),
		_d.previous, _d.submission_type, _authors, _payments, _transactions, btrim(_d.title),
		btrim(_d.abstract), nullif(btrim(_d.expertise), ''), nullif(btrim(_d.note), ''),
		true, 'submitted', _caller, true
	) returning id into _submission;
	update public.transactions set submission = _submission where id = any (_transactions);

	insert into public.submission_people (submission, position, scholar, name, email, affiliation)
	select _submission, p.ordinality, p.scholar,
		case when p.scholar is null then btrim(p.name) else '' end,
		case when p.scholar is null then lower(btrim(p.email)) end,
		case when p.scholar is null then coalesce(btrim(p.affiliation), '') else '' end
	from rows from (
		jsonb_to_recordset(_d.people) as (scholar uuid, name text, email text, affiliation text)
	) with ordinality as p;

	perform public._invite_author(p.id)
	from public.submission_people p
	where p.submission = _submission and p.scholar is null;

	perform public._save_answers(_submission, _d.answers);

	update public.submission_files set submission = _submission, draft = null
	where draft = _draft and state = 'ready';
	-- Any upload still under way goes with the draft.
	delete from public.submission_drafts where id = _draft;

	return jsonb_build_object(
		'submission_id', _submission,
		'externalid', _externalid,
		'editor', public._seat_editor(_submission)
	);
end;
$function$;

-- set_submissions_open_to_volunteers: open or close it to volunteers on many submissions under review.
-- The per-submission set_submission_open_to_volunteers admits whoever may answer volunteers for
-- each; this admits the venue's admins and top-role holders for any of them.
--
-- Own verdicts:
--   done      no longer under review, so volunteering is moot
--   updated   volunteering is now as asked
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
		elsif _open and _s.offers_closed and public._awaiting_check(_id) then
			_verdict := 'unchecked';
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

create or replace function public._files_status (_submission uuid) returns public.paper_files_status language sql security definer stable
set
	search_path='' as $$
	select case
		when not s.hosted or s.stage not in ('submitted', 'returned', 'checked') or s.status <> 'reviewing' then 'closed'
		when not exists (
			select from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = s.id and a.approved and r.priority > 0
		) then 'open'
		when s.new_files_allowed then 'allowed'
		else 'locked'
	end::public.paper_files_status
	from public.submissions s
	where s.id = _submission;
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
	if not _s.hosted or _s.stage not in ('submitted', 'returned', 'checked') or _s.status <> 'reviewing' then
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

-- _open_paper: lock a paper whose authors can still change, or refuse (RR058).
create or replace function public._open_paper (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions s
	where s.id = _submission and s.hosted and s.stage in ('submitted', 'returned', 'checked') and s.status = 'reviewing'
	for update;
	if not found then
		raise exception 'The authors of this paper can no longer change' using errcode = 'RR058';
	end if;
end;
$$;

-- While a paper waits, nobody but its editor is assigned and it is not opened to volunteers. The
-- same goes for one its authors withdrew, until its editor closes it out, and for one reviewed
-- here until an editor has checked it (editor_checks.sql).
-- Triggers rather than a check in each function, because a dozen of them seat people.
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
		if public._awaiting_check(new.id) then
			raise exception 'An editor has not checked this submission' using errcode = 'RR072';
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
	elsif public._awaiting_check(new.submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	return new;
end;
$$;

-- match_assignments: match a name from an import to a scholar, and assign them on every
-- unmatched assignment held under that name and role at the venue that the caller may
-- approve.
--
-- The scholar must already be an accepted, active volunteer in the role, the same rule
-- bulk_import_submissions holds named people to: matching is not a way to hand out a
-- role. A row is skipped, and kept, when the scholar is an author of or conflicted on
-- the submission, or when someone else already holds the role -- or, for a priority-0
-- role, any priority-0 assignment -- on it. If the scholar already has an assignment
-- there, typically a compensation claim filed before anyone could match them, it is
-- approved rather than duplicated.
--
-- Returns the submissions matched, so the client can send the scholar one digest, and
-- how many rows were skipped.
create or replace function public.match_assignments (
	_venue uuid,
	_name text,
	_role uuid,
	_scholar uuid
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_priority integer;
	_row public.unmatched_assignments;
	_existing uuid;
	_found boolean := false;
	_matched uuid[] := array[]::uuid[];
	_skipped integer := 0;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;

	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	if not exists (
		select 1
		from public.volunteers v
		where v.roleid = _role
			and v.scholarid = _scholar
			and v.active
			and v.accepted = 'accepted'
	) then
		raise exception 'A matched person must already be an accepted, active volunteer in that role'
			using errcode = 'RR019';
	end if;

	for _row in
		select *
		from public.unmatched_assignments u
		where u.venue = _venue and u.role = _role and u.name = _name
			and (public.can_approve_assignment(u.submission, u.role) or public.isPriorityZero(u.venue))
			and not public.is_recused(u.submission)
		order by u.created_at
		for update
	loop
		_found := true;

		if exists (
			select 1 from public.submissions s
			where s.id = _row.submission and _scholar = any (s.authors)
		)
		or exists (
			select 1 from public.conflicts c
			where c.submissionid = _row.submission and c.scholarid = _scholar
		)
		or exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _row.submission
				and a.approved
				and a.scholar <> _scholar
				and (a.role = _role or (_priority = 0 and r.priority = 0))
		)
		or (_priority <> 0 and (public._awaiting_payment(_row.submission) or public._awaiting_check(_row.submission))) then
			_skipped := _skipped + 1;
			continue;
		end if;

		select a.id into _existing
		from public.assignments a
		where a.submission = _row.submission and a.role = _role and a.scholar = _scholar
		limit 1;

		if found then
			update public.assignments set approved = true where id = _existing;
		else
			insert into public.assignments (venue, submission, scholar, role, offer, approved)
			values (_venue, _row.submission, _scholar, _role, false, true);
		end if;

		delete from public.unmatched_assignments where id = _row.id;
		_matched := _matched || _row.submission;
	end loop;

	if not _found then
		raise exception 'You cannot match any assignments under that name and role';
	end if;

	return jsonb_build_object('matched', to_jsonb(_matched), 'skipped', _skipped);
end;
$$;

--------------------------------------
-- assign_submissions: seat people on submissions the venue already has, from a list.
--
-- The bulk importer can name the person to seat on each manuscript, but only on rows it
-- creates: a manuscript the venue already has is skipped. Submissions authors paid for
-- here are exactly those, so an editor who has just made twenty-five assignments in the
-- venue's reviewing system had to make all twenty-five again by hand. This takes the same
-- list -- manuscript ID and who -- and seats each in one role.
--
-- Each row is {externalid, person} or {externalid, name}: a person the form resolved
-- against the role's volunteers, or a name that matched nobody, kept as an unmatched
-- assignment exactly as an import keeps one. Every row comes back with a verdict.
--
-- With _dry_run nothing is written, and the verdicts are the preview the form shows. That
-- is why the checks live here rather than in the form: conflicts and authorship on another
-- scholar's behalf are not all readable to the caller, and a preview the write then
-- disagreed with would be worse than none. Without it, rows whose verdict is not `ready` or
-- `keep` are SKIPPED rather than refused, so a list that went stale between preview and
-- confirm -- somebody else seated one of these papers meanwhile -- costs those rows and
-- nothing else, the same reason bulk import skips manuscripts it already has.
--
-- Verdicts:
--   missing         no submission at this venue has that manuscript ID
--   duplicate       an earlier row in the list names the same manuscript
--   done            the submission is no longer under review
--   recused         the caller wrote it or is conflicted on it
--   not_volunteer   the person is not an accepted, active volunteer in the role
--   author          the person wrote it
--   conflicted      the person declared a conflict on it
--   already         the person already holds this seat; nothing to do
--   held            someone else holds this role on it (or, for a priority-0 role, any
--                   priority-0 seat); `holder` names them
--   waiting         an imported name in this role is waiting to be matched on it
--   ready / seated  the person can be / was seated
--   keep / kept     the name can be / was kept as an unmatched assignment
create or replace function public.assign_submissions (
	_venue uuid,
	_role uuid,
	_rows jsonb,
	_dry_run boolean
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_priority integer;
	_row jsonb;
	_externalid text;
	_person uuid;
	_name text;
	_submission public.submissions;
	_holder uuid;
	_existing uuid;
	_verdict text;
	_seen text[] := array[]::text[];
	_results jsonb := '[]'::jsonb;
	_seated_by jsonb := '{}'::jsonb;
	_seated integer := 0;
	_kept integer := 0;
	_skipped integer := 0;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The same people who may bulk import: they are the ones managing a backlog.
	if not (public.isAdmin(_venue) or public.isPriorityZero(_venue)) then
		raise exception 'Only venue admins and editors can assign from a list'
			using errcode = '42501';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;

	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	if jsonb_typeof(_rows) is distinct from 'array' or jsonb_array_length(_rows) = 0 then
		raise exception 'No rows provided';
	end if;

	for _row in select * from jsonb_array_elements(_rows)
	loop
		_externalid := btrim(coalesce(_row->>'externalid', ''));
		_person := nullif(_row->>'person', '')::uuid;
		_name := nullif(btrim(coalesce(_row->>'name', '')), '');
		_holder := null;
		_verdict := null;

		if (_person is null) = (_name is null) then
			raise exception 'A row names either a scholar or an unmatched name';
		end if;

		-- Locked, so two people working the same list cannot both seat one paper.
		select s.* into _submission
		from public.submissions s
		where s.venue = _venue and s.externalid = _externalid
		for update;

		if not found then
			_verdict := 'missing';
		elsif _externalid = any(_seen) then
			_verdict := 'duplicate';
		elsif _submission.status <> 'reviewing' then
			_verdict := 'done';
		elsif _caller = any(_submission.authors) or public.isConflicted(_submission.id) then
			_verdict := 'recused';
		elsif _person is not null and not exists (
			select 1 from public.volunteers v
			where v.roleid = _role and v.scholarid = _person and v.active and v.accepted = 'accepted'
		) then
			_verdict := 'not_volunteer';
		elsif _person = any(_submission.authors) then
			_verdict := 'author';
		elsif _person is not null and exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission.id and c.scholarid = _person
		) then
			_verdict := 'conflicted';
		elsif _person is not null and exists (
			select 1 from public.assignments a
			where a.submission = _submission.id and a.role = _role and a.scholar = _person
				and a.approved
		) then
			_verdict := 'already';
		else
			-- One seat per role, and one priority-0 seat per submission, since marking a
			-- submission done pays every approved priority-0 assignment on it.
			select a.scholar into _holder
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission.id
				and a.approved
				and a.scholar is distinct from _person
				and (a.role = _role or (_priority = 0 and r.priority = 0))
			order by a.id
			limit 1;

			if _holder is not null then
				_verdict := 'held';
			elsif exists (
				select 1 from public.unmatched_assignments u
				where u.submission = _submission.id and u.role = _role
			) then
				_verdict := 'waiting';
			elsif _person is not null and _priority <> 0 and public._awaiting_payment(_submission.id) then
				_verdict := 'unpaid';
			elsif _person is not null and _priority <> 0 and public._awaiting_check(_submission.id) then
				_verdict := 'unchecked';
			elsif _person is not null then
				_verdict := 'ready';
			else
				_verdict := 'keep';
			end if;
		end if;

		if _verdict <> 'missing' then
			_seen := _seen || _externalid;
		end if;

		if not _dry_run then
			if _verdict = 'ready' then
				-- An offer or claim by the same person becomes their approved assignment
				-- rather than a duplicate beside it, as match_assignments does.
				select a.id into _existing
				from public.assignments a
				where a.submission = _submission.id and a.role = _role and a.scholar = _person
				order by a.id
				limit 1;

				if _existing is not null then
					update public.assignments set approved = true where id = _existing;
				else
					insert into public.assignments (venue, submission, scholar, role, offer, approved)
					values (_venue, _submission.id, _person, _role, false, true);
				end if;

				_seated_by := jsonb_set(
					_seated_by,
					array[_person::text],
					to_jsonb(coalesce((_seated_by->>_person::text)::integer, 0) + 1)
				);
				_seated := _seated + 1;
				_verdict := 'seated';
			elsif _verdict = 'keep' then
				insert into public.unmatched_assignments (venue, submission, role, name)
				values (_venue, _submission.id, _role, _name);
				_kept := _kept + 1;
				_verdict := 'kept';
			else
				_skipped := _skipped + 1;
			end if;
		end if;

		_results := _results || jsonb_build_object(
			'externalid', _externalid,
			'submission', case when _verdict = 'missing' then null else _submission.id end,
			'title', case when _verdict = 'missing' then null else _submission.title end,
			'verdict', _verdict,
			'holder', _holder
		);
	end loop;

	return jsonb_build_object(
		'rows', _results,
		'seated', _seated,
		'seated_by', _seated_by,
		'kept', _kept,
		'skipped', _skipped
	);
end;
$$;

-- erasures after a restore.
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

	-- Files on submitted papers stay for their other authors, but not who sent them or what they
	-- called them, which is often their name. Nor what they opened.
	update public.submission_files set uploader = null, original_name = '' where uploader = _scholar;
	update public.file_downloads set scholar = null where scholar = _scholar;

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

	-- Letters they wrote as an editor are the venue's word to its authors, so they stay, unsigned.
	update public.submission_letters set writer = null where writer = _scholar;
	update public.submission_checks set checker = null where checker = _scholar;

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

-- erase anyone, for a request that arrives by post or by email.
create or replace function public.erase_scholar (
	_scholar uuid default null,
	_note text default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only erase your own account' using errcode = 'RR006';
	end if;

	insert into public.erasures (subject, note)
	values (_target, _note)
	on conflict (subject) do nothing;

	return public.forget_scholar(_target);
end;
$$;

--
-- SECURITY DEFINER so it can read across tables whose policies would otherwise
-- hide a scholar's own assignments from them (venue anonymity rules are about
-- other people seeing them, not about them seeing themselves), with the same
-- self-or-steward check as erasure.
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
		'submission_files', (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public.submission_files f
			where f.uploader = _target and (f.draft is null or _target = _caller)),
		'file_downloads', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.file_downloads l
			where l.scholar = _target),
		-- Their own entry on each paper, not their co-authors' addresses.
		'authorship', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.submission_people p
			where p.scholar = _target or lower(p.email) = lower(_target_email)),
		'submission_answers', (select coalesce(jsonb_agg(to_jsonb(w)), '[]'::jsonb)
			from public.submission_answers w join public.submissions x on x.id = w.submission where _target = any (x.authors)),
		-- Not the author lists, which hold their co-authors' addresses.
		'author_change_requests', (select coalesce(jsonb_agg(to_jsonb(q) - 'people' - 'previous' - 'decider'), '[]'::jsonb)
			from public.author_change_requests q where q.proposer = _target),
		'submission_letters', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.submission_letters l where l.writer = _target),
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
