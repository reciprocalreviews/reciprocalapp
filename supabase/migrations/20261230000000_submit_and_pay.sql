-- Submitting a paper to a venue that reviews here (#59, #291): its authors and answers, its
-- manuscript ID, what its authors pay, and review waiting until they have.

--------------------------------------
-- Drafts hold the paper's authors.
alter table public.submission_drafts
add column people jsonb not null default '[]'::jsonb constraint submission_drafts_people_check check (
	jsonb_typeof(people)='array'
	and octet_length(people::text)<=200000
);

-- Replaced rather than overloaded: _people has a default, so callers without it still work.
drop function public.save_submission_draft (uuid, integer, text, text, text, text, jsonb, uuid, uuid);

create or replace function public.save_submission_draft (
	_draft uuid,
	_revision integer,
	_title text,
	_abstract text,
	_expertise text,
	_note text,
	_answers jsonb,
	_submission_type uuid default null,
	_previous uuid default null,
	-- Null leaves the authors as they were
	_people jsonb default null
) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_row public.submission_drafts;
begin
	-- One answer for a draft that is gone and one that is somebody else's.
	select * into _row from public.submission_drafts d
	where d.id = _draft and d.creator = _caller
	for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _row.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;
	if _submission_type is not null and not exists (
		select from public.submission_types t where t.id = _submission_type and t.venue = _row.venue
	) then
		raise exception 'That submission type is not this venue''s';
	end if;
	if _previous is not null and not exists (
		select from public.submissions s
		where s.id = _previous and s.venue = _row.venue and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here';
	end if;
	return query
	update public.submission_drafts d
	set
		title = _title,
		abstract = _abstract,
		expertise = _expertise,
		note = _note,
		answers = _answers,
		people = coalesce(_people, d.people),
		submission_type = _submission_type,
		previous = _previous,
		revision = d.revision + 1,
		updated_at = now()
	where d.id = _draft
	returning d.revision, d.updated_at;
end;
$function$;

alter function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_submission_draft (
	uuid,
	integer,
	text,
	text,
	text,
	text,
	jsonb,
	uuid,
	uuid,
	jsonb
) to authenticated;


--------------------------------------
-- Charging authors and seating an editor, shared by both ways a submission is made.
create or replace function public._charge_authors (
	_caller uuid,
	_venue uuid,
	_currency uuid,
	_authors uuid[],
	_payments integer[],
	_purpose text
) returns uuid[] language plpgsql security definer
set
	search_path='' as $function$
declare
	_transactions uuid[] := array[]::uuid[];
	_i integer;
	_txn_id uuid;
	_token_ids uuid[];
begin
	for _i in 1 .. cardinality(_authors) loop
		-- There is nothing to collect from someone who pays nothing.
		if coalesce(_payments[_i], 0) = 0 then
			_transactions := _transactions || '00000000-0000-0000-0000-000000000000'::uuid;
			continue;
		end if;

		insert into public.transactions (
			creator, from_scholar, from_venue, to_scholar, to_venue,
			tokens, currency, purpose, status
		) values (
			_caller, _authors[_i], null, null, _venue,
			array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_payments[_i]]),
			_currency, _purpose, 'proposed'
		) returning id into _txn_id;

		-- Attribute this author's token movement to this author's charge. Set inside
		-- the loop, not once for the function: each author is a separate transaction,
		-- and one GUC for the whole call would file every movement under the last id.
		perform set_config('app.txn', _txn_id::text, true);

		if _authors[_i] = _caller then
			-- Exactly this many of the submitter's tokens, under lock. RR003 surfaces the
			-- specific "insufficient tokens" message.
			_token_ids := public._move_tokens(
				_currency, _caller, null, null, _venue,
				_payments[_i], 'You do not have enough tokens to pay your submission charge'
			);
			update public.transactions set status = 'approved', tokens = _token_ids where id = _txn_id;
		end if;

		perform set_config('app.txn', '', true);

		_transactions := _transactions || _txn_id;
	end loop;
	return _transactions;
end;
$function$;

alter function public._charge_authors (uuid, uuid, uuid, uuid[], integer[], text) OWNER to "postgres";

revoke
execute on function public._charge_authors (uuid, uuid, uuid, uuid[], integer[], text)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public._seat_editor (_submission uuid) returns uuid language plpgsql security definer
set
	search_path='' as $function$
declare
	_venue uuid;
	_editor uuid;
	_role uuid;
begin
	select s.venue, ce.scholar, ce.role into _venue, _editor, _role
	from public.submissions s
	cross join lateral public._choose_editor(s.venue, s.authors, s.id) ce
	where s.id = _submission;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_venue, _submission, _editor, _role, false, true);
	end if;
	return _editor;
end;
$function$;

alter function public._seat_editor (uuid) OWNER to "postgres";

revoke
execute on function public._seat_editor (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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
	_transactions uuid[];
	_submission_id uuid;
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

	_transactions := public._charge_authors(_caller, _venue, _currency, _authors, _payments, _purpose);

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

	_editor := public._seat_editor(_submission_id);

	-- Return the new submission id, and who is editing it. A null editor is the
	-- caller's cue to send the "this submission needs an editor" notice instead of
	-- the "you were assigned one" notice.
	return jsonb_build_object('submission_id', _submission_id, 'editor', _editor);
end;
$function$;

--------------------------------------
-- Review waits for unpaid charges.
-- Whether a paper reviewed here is waiting for its authors to pay: any author's charge is not
-- approved, and the venue has review wait for that. Never true of a paper reviewed elsewhere.
create or replace function public._awaiting_payment (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select 1
		from public.submissions s
		join public.venues v on v.id = s.venue
		join public.transactions t on t.id = any (s.transactions)
		where s.id = _submission
			and s.hosted
			and s.status = 'reviewing'
			and v.review_waits_for_payment
			and t.status <> 'approved'
	);
$$;

alter function public._awaiting_payment (uuid) OWNER to "postgres";

revoke
execute on function public._awaiting_payment (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- The same, for whoever may know what the authors were charged. Anyone else is told false.
create or replace function public.awaits_payment (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select public.can_see_submission_authors(_submission) and public._awaiting_payment(_submission);
$$;

alter function public.awaits_payment (uuid) OWNER to "postgres";

revoke
execute on function public.awaits_payment (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.awaits_payment (uuid) to authenticated;

-- While a paper waits, nobody but its editor is assigned and it is not opened to volunteers.
-- Triggers rather than a check in each function, because a dozen of them seat people.
create or replace function public.review_waits_for_payment () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if tg_table_name = 'submissions' then
		if public._awaiting_payment(new.id) then
			raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
		end if;
	elsif public._awaiting_payment(new.submission)
		and (select r.priority from public.roles r where r.id = new.role) <> 0 then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	end if;
	return new;
end;
$$;

alter function public.review_waits_for_payment () OWNER to "postgres";

revoke
execute on function public.review_waits_for_payment ()
from
	public,
	anon,
	authenticated,
	service_role;

create or replace trigger submissions_wait_for_payment
before update of offers_closed on public.submissions for each row when (
	old.offers_closed
	and not new.offers_closed
)
execute function public.review_waits_for_payment ();

create or replace trigger assignments_wait_for_payment_on_insert
before insert on public.assignments for each row when (new.approved)
execute function public.review_waits_for_payment ();

create or replace trigger assignments_wait_for_payment_on_approval
before update of approved on public.assignments for each row when (
	new.approved
	and not old.approved
)
execute function public.review_waits_for_payment ();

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
		or (_priority <> 0 and public._awaiting_payment(_row.submission)) then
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

--------------------------------------
-- The manuscript ID and authors of a paper reviewed here are not edited.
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
	submission uuid not null references public.submissions (id) on delete cascade,
	position integer not null constraint submission_people_position_check check (position>0),
	-- Null for someone without an account
	scholar uuid default null references public.scholars (id) on delete set null,
	-- For someone without an account only; an account has its own name and address
	name text not null default '' constraint submission_people_name_check check (char_length(name)<=200),
	email text default null constraint submission_people_email_check check (char_length(email)<=320),
	affiliation text not null default '' constraint submission_people_affiliation_check check (char_length(affiliation)<=300),
	primary key (submission, position),
	constraint submission_people_scholar_unique unique (submission, scholar)
);

create index submission_people_scholar_index on public.submission_people using btree (scholar);

create index submission_people_email_index on public.submission_people using btree (lower(email));

alter table public.submission_people OWNER to postgres;

alter table public.submission_people ENABLE row LEVEL SECURITY;

-- Read through submission_people_for and written by submit_draft.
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
			and public.isAssigned(_submission)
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

-- Everyone who wrote a paper, for whoever may know who its authors are. Addresses only for the
-- authors themselves and the people editing it.
create or replace function public.submission_people_for (_submission uuid) returns table (
	"position" integer,
	scholar uuid,
	name text,
	email text,
	affiliation text
) language sql security definer stable
set
	search_path='' as $$
	select p.position, p.scholar, p.name,
		case when public.isAuthor(_submission) or public._edits_submission(_submission) then p.email end,
		p.affiliation
	from public.submission_people p
	where p.submission = _submission
		and public.can_see_submission_authors(_submission)
	order by p.position;
$$;

alter function public.submission_people_for (uuid) OWNER to "postgres";

revoke
execute on function public.submission_people_for (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.submission_people_for (uuid) to authenticated;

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

	-- A choice whose options have changed since it was answered needs answering again.
	if exists (
		select from public.submission_questions q
		where q.venueid = _v.id and q.required and not public._is_answer(q, _d.answers ->> q.id::text)
	) then
		raise exception 'The venue''s questions need answers' using errcode = 'RR051';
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

	insert into public.submission_answers (submission, question, kind, prompt, answer, audience, rank)
	select _submission, q.id, q.kind, q.prompt, _d.answers ->> q.id::text, q.audience, q.rank
	from public.submission_questions q
	where q.venueid = _v.id and public._is_answer(q, _d.answers ->> q.id::text);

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

--------------------------------------
-- Erasure and the data export cover authors and answers.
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
