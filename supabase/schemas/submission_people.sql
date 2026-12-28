--------------------------------------
-- Schema
--
-- What an author hands over when they submit a paper to a venue that reviews papers here (#59),
-- beyond the row in public.submissions: everyone who wrote it, and their answers to the venue's
-- questions.
--
-- Neither table is audited (audit_log.sql) or published to supabase_realtime, like the drafts
-- they come from: contact details and answers must be deletable, and the audit log keeps rows
-- forever.
--
-- submissions.authors holds only the authors with accounts, because recusal, visibility and
-- charges all work on accounts. This is the full list, in the order it is published.
create table if not exists public.submission_people (
	id uuid default gen_random_uuid() not null constraint submission_people_id_key unique,
	submission uuid not null references public.submissions (id) on delete cascade,
	position integer not null constraint submission_people_position_check check (position>0),
	-- Null for someone without an account
	scholar uuid default null references public.scholars (id) on delete set null,
	-- For someone without an account only; an account has its own name and address
	name text not null default '' constraint submission_people_name_check check (char_length(name)<=200),
	email text default null constraint submission_people_email_check check (char_length(email)<=320),
	affiliation text not null default '' constraint submission_people_affiliation_check check (char_length(affiliation)<=300),
	-- When they said they did not write it. They stay listed until an editor settles it.
	disowned_at timestamptz default null,
	primary key (submission, position),
	constraint submission_people_scholar_unique unique (submission, scholar)
);

create index submission_people_scholar_index on public.submission_people using btree (scholar);

create index submission_people_email_index on public.submission_people using btree (lower(email));

alter table public.submission_people OWNER to postgres;

alter table public.submission_people ENABLE row LEVEL SECURITY;

-- Read through submission_people_for, and written by submit_draft and the functions in
-- author_invitations.sql.
revoke all on table public.submission_people
from
	anon,
	authenticated,
	service_role;

-- An answer keeps the question's wording and audience as they were when it was given, so a
-- venue that edits a question later changes neither what an author said nor who reads it.
create table if not exists public.submission_answers (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	question uuid default null references public.submission_questions (id) on delete set null,
	kind public.submission_question_kind not null,
	prompt text not null,
	answer text not null constraint submission_answers_answer_check check (char_length(answer)<=5000),
	audience public.submission_question_audience not null,
	rank integer not null
);

create index submission_answers_submission_index on public.submission_answers using btree (submission);

create index submission_answers_question_index on public.submission_answers using btree (question);

alter table public.submission_answers OWNER to postgres;

alter table public.submission_answers ENABLE row LEVEL SECURITY;

revoke all on table public.submission_answers
from
	anon,
	authenticated,
	service_role;

grant
select
	on table public.submission_answers to authenticated;

-- The next number a venue gives a paper. Its own table because everyone can read venues, and
-- how many papers one has had is the venue's business.
create table if not exists public.venue_manuscript_numbers (
	venue uuid not null primary key references public.venues (id) on delete cascade,
	next integer not null default 1
);

alter table public.venue_manuscript_numbers OWNER to postgres;

alter table public.venue_manuscript_numbers ENABLE row LEVEL SECURITY;

revoke all on table public.venue_manuscript_numbers
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Security
-- Whether the caller edits a submission's venue: an admin, a top-role volunteer, or whoever is
-- seated as its editor. Never someone recused from it.
create or replace function public._edits_submission (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select not public.is_recused(_submission) and exists (
		select 1
		from public.submissions s
		where s.id = _submission
			and (
				public.isAdmin(s.venue)
				or public.isPriorityZero(s.venue)
				or exists (
					select 1
					from public.assignments a
					join public.roles r on r.id = a.role
					where a.submission = s.id
						and a.scholar = (select auth.uid())
						and a.approved
						and r.priority = 0
				)
			)
	);
$$;

alter function public._edits_submission (uuid) OWNER to "postgres";

revoke
execute on function public._edits_submission (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Authors read every answer they gave. An editor does too, and anyone assigned reads the ones
-- meant for them, unless they are recused.
create or replace function public.can_read_answer (
	_submission uuid,
	_audience public.submission_question_audience
) returns boolean language sql security definer stable
set
	search_path='' as $$
	select public.isAuthor(_submission)
		or public._edits_submission(_submission)
		or (
			_audience = 'assigned'
			-- Once they have said they have no conflict and will keep it confidential
			and exists (
				select from public.assignments a
				where a.submission = _submission and a.scholar = (select auth.uid())
					and a.approved and a.confirmed_at is not null
			)
			and not public.is_recused(_submission)
		);
$$;

alter function public.can_read_answer (uuid, public.submission_question_audience) OWNER to "postgres";

revoke
execute on function public.can_read_answer (uuid, public.submission_question_audience)
from
	public,
	anon,
	service_role;

grant
execute on function public.can_read_answer (uuid, public.submission_question_audience) to authenticated;

create policy "authors, editors and those assigned can view answers" on public.submission_answers for
select
	to authenticated using (public.can_read_answer (submission, audience));

--------------------------------------
-- Submitting
-- _next_manuscript_id: a revision takes its original's ID and the first unused .R1, .R2, …;
-- anything else takes the venue's pattern and its next unused number. Numbers don't restart
-- each year. An ID may already be in use because the venue recorded papers before it hosted.
create or replace function public._next_manuscript_id (_venue uuid, _previous uuid) returns text language plpgsql security definer
set
	search_path='' as $function$
declare
	_pattern text;
	_base text;
	_n integer;
	_id text;
begin
	-- Two papers submitted at once wait here, so they can't take the same ID.
	insert into public.venue_manuscript_numbers (venue) values (_venue) on conflict (venue) do nothing;
	select next into _n from public.venue_manuscript_numbers where venue = _venue for update;

	if _previous is not null then
		select regexp_replace(s.externalid, '\.R\d+$', '') into _base
		from public.submissions s where s.id = _previous;
		_n := 1;
		loop
			_id := _base || '.R' || _n;
			exit when not exists (select from public.submissions where venue = _venue and externalid = _id);
			_n := _n + 1;
		end loop;
		return _id;
	end if;

	select replace(manuscript_id_pattern, '{year}', extract(year from now() at time zone 'utc')::text)
	into _pattern
	from public.venues where id = _venue;
	loop
		_id := replace(_pattern, '{number}', _n::text);
		_n := _n + 1;
		exit when not exists (select from public.submissions where venue = _venue and externalid = _id);
	end loop;
	update public.venue_manuscript_numbers set next = _n where venue = _venue;
	return _id;
end;
$function$;

alter function public._next_manuscript_id (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._next_manuscript_id (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Whether an answer would do for a question. Mirrored by `answered` in
-- src/lib/data/submissionDraft.ts, where a statement agreed to is 'agreed'.
create or replace function public._is_answer (
	_question public.submission_questions,
	_answer text
) returns boolean language sql immutable
set
	search_path='' as $$
	select _answer is not null and case _question.kind
		when 'statement' then _answer = 'agreed'
		when 'choice' then _answer = any (_question.options)
		else btrim(_answer, E' \t\n\r') <> ''
	end;
$$;

alter function public._is_answer (public.submission_questions, text) OWNER to "postgres";

revoke
execute on function public._is_answer (public.submission_questions, text)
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

alter function public.submit_draft (uuid, integer) OWNER to "postgres";

revoke
execute on function public.submit_draft (uuid, integer)
from
	public,
	anon,
	service_role;

grant
execute on function public.submit_draft (uuid, integer) to authenticated;
