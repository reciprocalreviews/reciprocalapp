/* SCHEMA  */
-- The status of a submission, in relation to payments.
create type public.submission_status as enum('reviewing', 'done');

alter type public.submission_status OWNER to "postgres";

-- Where a paper reviewed here has got to (#59). `status` still says whether its payments are
-- settled, for hosted and other papers alike.
create type public.submission_stage as enum(
	'submitted',
	'withdrawn',
	'returned',
	'checked',
	'rejected',
	'decided'
);

alter type public.submission_stage OWNER to "postgres";

create table submissions (
	-- The unique ID of the submission
	id uuid not null default gen_random_uuid() primary key,
	-- The venue to which the submission corresponds
	venue uuid not null references venues (id),
	-- The external unique identifier of the submission, such as a submission number or manuscript number.
	-- No leading or trailing whitespace: every lookup by manuscript ID (Check payments, compensation
	-- requests, predecessor links) is an exact match on a trimmed ID, so a pasted trailing space made
	-- a paid submission read as never submitted.
	externalid text not null constraint submissions_externalid_trimmed check (externalid!~'^\s|\s$'),
	-- An optional free-text link to a previous external submission id, for a predecessor that is not (yet)
	-- on this platform. Retained for bulk import and the multi-year transition period.
	previousid text default null,
	-- An optional explicit foreign key to a previous submission on this platform (a resubmission chain).
	-- Null if there is no on-platform predecessor.
	previous uuid default null references submissions (id) on delete set null,
	-- The submission type of the paper
	submission_type uuid not null references submission_types (id),
	-- The scholars associated with the submission. The non-empty requirement is
	-- waived for imported rows: a bulk import knows the manuscript exists before it
	-- knows who on this platform wrote it.
	authors uuid[] not null constraint submissions_authors_check check (
		imported
		or cardinality(authors)>0
	),
	-- The token amounts proposed for the submission, corresponding to the authors
	payments integer[] not null constraint submissions_payments_nonempty_check check (
		imported
		or cardinality(payments)>0
	),
	-- The transactions corresponding to the payments, corresponding to the authors. Null uuid of not yet paid.
	transactions uuid[] not null constraint submissions_transactions_nonempty_check check (
		imported
		or cardinality(transactions)>0
	),
	-- The three arrays stay aligned whether or not the row was imported.
	constraint submissions_check check (cardinality(payments)=cardinality(authors)),
	constraint submissions_check1 check (cardinality(transactions)=cardinality(authors)),
	-- An optional title for public volunteering
	title text not null default ''::text,
	-- An optional description of expertise required for public volunteering
	expertise text default null,
	-- The status of the submission in relation to payments.
	status submission_status not null default 'reviewing',
	-- When the submission was marked done (null while still under review).
	-- Set by the mark_submission_done RPC; cannot be reverted.
	completed_at timestamp with time zone default null,
	-- True when volunteering for this submission has been closed while it is still under
	-- review -- typically because every seat has a reviewer, but some of them have
	-- not yet registered, so their assignments are still pending. Blocks new offers in
	-- every role (see the assignments INSERT policy); existing offers stay. Written only
	-- by set_submission_open_to_volunteers, by anyone who may answer volunteers for it.
	offers_closed boolean not null default false,
	-- True when the row came from bulk_import_submissions rather than an author
	-- submitting through the app. Imported rows are exempt from the non-empty
	-- author/payment/transaction checks above, because a bulk import records that a
	-- manuscript exists before anyone has paid for it.
	imported boolean not null default false,
	-- Free text an editor may attach; also carries the bulk import's note.
	note text,
	-- Added with bulk import so imported rows have a meaningful ordering. UTC
	-- explicitly rather than now(), so it does not depend on the server timezone.
	created_at timestamp with time zone not null default timezone ('utc'::text, now()),
	-- Whether this paper is reviewed here rather than in the venue's own system. Fixed when it
	-- is submitted, so a venue can switch without disturbing papers under way.
	hosted boolean not null default false,
	-- Set for hosted papers only.
	stage public.submission_stage default null,
	abstract text default null constraint submissions_abstract_check check (char_length(abstract)<=10000),
	-- The author who submitted a hosted paper. Clients cannot read it: it names an author.
	submitter uuid default null references public.scholars (id) on delete set null,
	-- Whether an editor has let the authors send one new file after a reviewer was assigned.
	-- Clients read it through files_status.
	new_files_allowed boolean not null default false,
	constraint submissions_hosted_check check (hosted=(stage is not null))
);

alter table public.submissions OWNER to "postgres";

-- One row per manuscript per venue. Bulk import relies on this to resolve a
-- previousid to an on-platform predecessor unambiguously.
create unique index if not exists submissions_venue_externalid_unique on public.submissions using btree (venue, externalid);

grant all on table public.submissions to "anon";

grant all on table public.submissions to "authenticated";

grant all on table public.submissions to "service_role";

-- Lock the completion state (status, completed_at) from direct UPDATEs: only the
-- mark_submission_done RPC (SECURITY DEFINER) may write them. A column-level
-- revoke is ineffective while authenticated holds the TABLE-level UPDATE granted
-- by `grant all` above, so remove the table-level UPDATE and re-grant only the
-- editable columns. (The author list among these is further gated to priority-0
-- assigned scholars by the enforce_submission_author_edits trigger, which also keeps
-- the submission type to that editor and locks a done submission against its authors.)
-- offers_closed is left out too: set_submission_open_to_volunteers writes it. `venue`
-- is left out because a submission never moves: its payments were made in that venue's
-- currency, and its assignments are that venue's. `note` is in, because the note is
-- the authors' and editor's to keep. `authors`, `payments` and `transactions` are left
-- out: only create_submission and the other definer functions write them, and a client
-- that could rewrite `transactions` could point refund_submissions at someone else's
-- payment.
revoke
update on public.submissions
from
	authenticated;

grant
update (
	externalid,
	previousid,
	previous,
	submission_type,
	title,
	expertise,
	note
) on public.submissions to authenticated;

-- Who wrote a submission is private to the people can_see_submission_authors admits (#254),
-- and row-level security cannot hide a column. So, as with UPDATE above, the table-level
-- SELECT goes and every column but `authors`, `payments` and `transactions` is granted
-- back. Those three are read through submission_authors and my_submissions. A filter on a
-- revoked column is refused too (42501), which is what stops a client asking "which
-- submissions did this scholar write?". Policies may still read them: privilege checks
-- apply to the query's columns, not to a policy's.
revoke
select
	on public.submissions
from
	anon,
	authenticated;

grant
select
	(
		id,
		venue,
		externalid,
		previousid,
		previous,
		submission_type,
		title,
		expertise,
		status,
		completed_at,
		offers_closed,
		imported,
		note,
		created_at,
		hosted,
		stage,
		abstract
	) on public.submissions to anon,
	authenticated;

-- Clients never insert a submission: create_submission and bulk_import_submissions check who
-- the authors are and take the payment, and an inserted row could claim any of it.
revoke insert on public.submissions
from
	authenticated,
	anon;

-- `grant all` above also confers TABLE-level DELETE; deletion is denied to
-- clients (see the deny policy above), so remove the privilege as well.
revoke delete on public.submissions
from
	authenticated,
	anon;

--------------------------------------
-- Indexes
create index submissions_previous_index on public.submissions using btree (previous);

-- The submission a transaction charged for or paid for work on. Declared here, not with
-- the column, because public.transactions loads before this file. A deleted submission
-- leaves its transactions standing, unlinked.
alter table only public.transactions
add constraint "transactions_submission_fkey" foreign KEY (submission) references public.submissions (id) on delete set null;

create index transactions_submission_index on public.transactions using btree (submission)
where
	submission is not null;

create index submissions_scholar_index on public.submissions using btree (authors);

create index submissions_venue_index on public.submissions using btree (venue);

--------------------------------------
-- Security
alter table public.submissions ENABLE row LEVEL SECURITY;

-- No client path deletes a submission: deletion would destroy its assignment
-- history. service_role keeps its grant for administrative and recovery work.
create policy "submissions cannot be deleted" on public.submissions for DELETE to authenticated using (false);

-- An inactive venue takes no new submissions and does not reopen volunteering (#42). One trigger
-- rather than a check in each writer, because three paths insert submissions -- the client,
-- create_submission and bulk_import_submissions -- and a rule repeated three times is a rule
-- that will one day be missing from a fourth. A refused create_submission rolls back the
-- charges it wrote first, so nobody is billed for a submission that was never made.
--
-- Closing volunteering stays allowed: it winds work down. Only reopening it is new work.
create or replace function public.submissions_need_active_venue () RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER
set
	"search_path" to '' as $$
begin
	if tg_op = 'INSERT' or (old.offers_closed and not new.offers_closed) then
		if public.isVenueInactive(new.venue) then
			raise exception 'This venue is inactive' using errcode = 'RR028';
		end if;
	end if;
	return new;
end;
$$;

alter function public.submissions_need_active_venue () OWNER to postgres;

create trigger submissions_need_active_venue
before insert or update of offers_closed on public.submissions for each row
execute function public.submissions_need_active_venue ();

--------------------------------------
-- RPCs (defined in migration 20260608000000_atomic_crud.sql)
-- _choose_editor: who to seat as a submission's editor, if anyone. The one place the rule
-- lives; new submissions, bulk imports and the conflict handoff all ask it.
--
-- An editor is eligible when they are an accepted, active volunteer in one of the venue's
-- top-priority roles, are not an author of the submission, and have not declared a conflict
-- with it. The venue's default editor is chosen when eligible; otherwise the only eligible
-- editor, when there is exactly one; otherwise nobody. A priority-0 assignment is also a
-- compensation commitment (mark_submission_done pays every one on the submission), so the
-- choice must be unambiguous: several eligible editors and no eligible default would mean an
-- arbitrary pick, and seating them all would mean several editor fees per paper.
--
-- plpgsql rather than sql so that it can read public.conflicts, which is declared after
-- this file. _submission is null when there is no submission yet to be conflicted with.
create or replace function public._choose_editor (_venue uuid, _authors uuid[], _submission uuid) returns table (scholar uuid, role uuid) language plpgsql stable security definer
set
	search_path='' as $function$
begin
	return query
	with eligible as (
		select distinct on (v.scholarid) v.scholarid as scholar, r.id as role
		from public.roles r
		join public.volunteers v on v.roleid = r.id
		where r.venueid = _venue
			and r.priority = 0
			and v.active
			and v.accepted = 'accepted'
			and not (v.scholarid = any(coalesce(_authors, array[]::uuid[])))
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission and c.scholarid = v.scholarid
			)
		order by v.scholarid, r.id
	)
	select e.scholar, e.role
	from eligible e
	where e.scholar = (select d.default_editor from public.venues d where d.id = _venue)
		or (select count(*) from eligible) = 1
	limit 1;
end;
$function$;

alter function public._choose_editor (uuid, uuid[], uuid) OWNER to "postgres";

revoke
execute on function public._choose_editor (uuid, uuid[], uuid)
from
	public,
	anon,
	authenticated;

-- _charge_authors: a proposed payment from each paying author to the venue, one entry per
-- author, with the nil uuid for someone who pays nothing. The caller's own is settled now, so
-- a caller who can't pay aborts the whole submission; co-authors approve theirs later.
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

-- _seat_editor: assign a new submission to the editor public._choose_editor names, if any, and
-- say who. Null is the caller's cue to tell the venue that the submission needs one.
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

-- create_submission: create the proposed payment transactions for each paying
-- author, immediately approve the submitter's own charge (moving their tokens to
-- the venue), and insert the submission with aligned authors/payments/
-- transactions arrays — all atomically, so a partial failure can't orphan
-- proposed transactions or violate the array-cardinality CHECK constraints.
-- Author resolution and balance pre-checks (reads) stay in the application
-- layer; this function receives already-resolved author ids and charges.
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

revoke
execute on function public.create_submission (
	uuid,
	text,
	text,
	uuid,
	uuid,
	uuid[],
	integer[],
	text,
	text,
	text,
	text
)
from
	public;

grant
execute on function public.create_submission (
	uuid,
	text,
	text,
	uuid,
	uuid,
	uuid[],
	integer[],
	text,
	text,
	text,
	text
) to authenticated;

alter publication supabase_realtime
add table submissions;

--------------------------------------
-- RPC (authoritative definition from migration 20261011000000_bulk_import_priority_zero)
create or replace function public.bulk_import_submissions (
	_venueid uuid,
	_submissions jsonb,
	_import_note text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _admin_id uuid;
    _currency uuid;
    _count integer;
    _mint_amount integer;
    _submission_ids uuid[];
    _new_submission_id uuid;
    _transaction_id uuid;
    _row jsonb;
    _previousid text;
    _previous uuid;
    _type_cost integer;
    _tokens uuid[];
    _editor_role uuid;
    _editor uuid;
    _seated integer := 0;
    _entry jsonb;
    _entry_person uuid;
    _entry_role uuid;
    _entry_priority integer;
    _row_roles uuid[];
    _row_priority_zero boolean;
    _row_editor_seated boolean;
    _entry_name text;
    _unmatched integer := 0;
    _seated_by jsonb := '{}'::jsonb;
    _waiting integer := 0;
    _skipped integer := 0;
begin
    _admin_id := (select auth.uid());

    if _admin_id is null then
        raise exception 'Authentication required';
    end if;

    -- The venue's priority-0 editors as well as its admins: they are the ones managing
    -- submissions. Neither can spend anything here -- the mint below is only proposed,
    -- and a minter still has to approve it.
    if not (public.isadmin(_venueid) or public.ispriorityzero(_venueid)) then
        raise exception 'Only venue admins and editors can bulk import submissions';
    end if;

    select currency into _currency
    from public.venues
    where id = _venueid;

    if _currency is null then
        raise exception 'Venue not found';
    end if;

    _count := jsonb_array_length(_submissions);
    if _count = 0 then
        raise exception 'No submissions provided';
    end if;

    _mint_amount := 0;

    -- Resolve the venue's editor once, by the same rule as create_submission. Imported rows
    -- carry no authors and cannot have conflicts yet, so the answer is the same for every
    -- row.
    select ce.scholar, ce.role into _editor, _editor_role
    from public._choose_editor(_venueid, array[]::uuid[], null) ce;

    _submission_ids := array[]::uuid[];
    for _row in select * from jsonb_array_elements(_submissions)
    loop
        _previousid := nullif(_row->>'previousid', '');

        -- Best-effort resolve the free-text predecessor to an on-platform
        -- submission in this venue. Unresolved (off-platform) predecessors
        -- keep previousid only, with previous left null.
        _previous := null;
        if _previousid is not null then
            select id into _previous
            from public.submissions
            where venue = _venueid and externalid = _previousid
            limit 1;
        end if;

        insert into public.submissions (
            venue,
            externalid,
            previousid,
            previous,
            authors,
            payments,
            transactions,
            title,
            expertise,
            submission_type,
            note,
            imported
        ) values (
            _venueid,
            _row->>'externalid',
            _previousid,
            _previous,
            array[]::uuid[],
            array[]::integer[],
            array[]::uuid[],
            coalesce(_row->>'title', ''),
            nullif(_row->>'expertise', ''),
            (_row->>'submission_type')::uuid,
            nullif(_row->>'note', ''),
            true
        ) on conflict (venue, externalid) do nothing
        returning id into _new_submission_id;

        -- Already at this venue: skip the row and carry on with the batch.
        --
        -- An export of a venue's queue is exported again next month still carrying last
        -- month's manuscripts, so an overlap with what is already here is the ordinary
        -- shape of this feature's input rather than a mistake in the file. Without this,
        -- submissions_venue_externalid_unique raised 23505 and rolled the whole import
        -- back, and the only way to import the new rows was to delete the old ones from
        -- the file by hand. The form flags these rows before submitting and leaves them
        -- out; this clause is what makes a list of existing IDs that has gone stale --
        -- the page left open while somebody else imported -- cost those rows and nothing
        -- else.
        --
        -- Targeted at (venue, externalid) rather than a bare `do nothing`, so any other
        -- unique violation is still an error rather than a submission that silently
        -- vanishes from the batch.
        --
        -- `continue` lands ahead of the people loop, the sole-editor fallback, the
        -- waiting count and the mint: a row that was not written seats nobody, is not
        -- waiting for an editor, and funds nothing.
        if not found then
            _skipped := _skipped + 1;
            continue;
        end if;

        _submission_ids := _submission_ids || _new_submission_id;

        -- A row may name one person per venue role. An export carrying both an
        -- "Editor in Chief" column and an "Editor" column names two different people
        -- in two different roles on the same manuscript, and reading only one of them
        -- throws the other away. The client resolves each name against the venue's own
        -- volunteers and refuses to submit a row it could not; every entry is checked
        -- again here because a rule that lives only in the form is a rule that holds
        -- only for people who use the form -- the same reason create_submission
        -- re-checks its own charges. Any raise below rolls the whole import back,
        -- including submissions and assignments earlier rows already wrote: a
        -- half-seated batch is worse than none, and reaching this means the form was
        -- bypassed.
        --
        -- The submission is inserted above, before these checks run. That is fine and
        -- deliberate -- a raise anywhere aborts the transaction -- so there is nothing
        -- to gain by hoisting the validation.
        --
        -- RESET PER ROW. These two carry the per-submission guarantees below, and
        -- `declare` runs once per call, not once per row. Leaking either would let the
        -- first row's editor suppress the fallback for every row after it, silently:
        -- right submission count, right mint, no error, and nothing else holding an
        -- editor.
        _row_roles := array[]::uuid[];
        _row_priority_zero := false;
        _row_editor_seated := false;

        if jsonb_typeof(coalesce(_row->'people', '[]'::jsonb)) <> 'array' then
            raise exception 'A row''s people must be a list of person and role pairs';
        end if;

        for _entry in select * from jsonb_array_elements(coalesce(_row->'people', '[]'::jsonb))
        loop
            _entry_person := nullif(_entry->>'person', '')::uuid;
            _entry_role := nullif(_entry->>'person_role', '')::uuid;
            _entry_name := nullif(btrim(coalesce(_entry->>'name', '')), '');

            -- A blank cell in one role's column says nothing about the other roles on
            -- the same row, so it is skipped rather than refused.
            continue when _entry_person is null and _entry_name is null;

            if _entry_person is not null and _entry_name is not null then
                raise exception 'An entry names either a scholar or an unmatched name, not both';
            end if;

            if _entry_role is null then
                raise exception 'A named person needs a role to be seated in';
            end if;

            select r.priority into _entry_priority
            from public.roles r
            where r.id = _entry_role and r.venueid = _venueid;

            if _entry_priority is null then
                raise exception 'That role does not belong to this venue';
            end if;

            -- One seat per role per submission. The form offers each role exactly one
            -- column, so two of them cannot target the same role; nothing outside the
            -- form is bound by that, and two assignments in one role are two claims on
            -- the venue's reserve for one piece of work. Refused rather than
            -- de-duplicated, so a caller cannot decide which of the two survives.
            if _entry_role = any(_row_roles) then
                raise exception 'A submission cannot seat two people in the same role';
            end if;

            -- At most one priority-0 seat per submission -- stated by PRIORITY, not by
            -- role identity. mark_submission_done pays every approved priority-0
            -- assignment on a submission, so a second one is a second editor's fee for
            -- one paper. roles.priority carries no per-venue uniqueness constraint,
            -- which is why the sole-editor lookup above already says `order by r.id
            -- limit 1`; two distinct priority-0 roles would be two distinct columns in
            -- the form, and checking the priority is what covers that.
            if _entry_priority = 0 and _row_priority_zero then
                raise exception 'A submission can have only one editor';
            end if;

            -- A name the platform does not know yet is kept as an unmatched assignment
            -- rather than thrown away, so whoever approves it can match it once the person
            -- joins (public.match_assignments). It still occupies the role for the two
            -- checks above, and an unmatched editor still suppresses the sole-editor
            -- fallback below -- the file says someone else edits this paper -- but it does
            -- not count as assigned: nobody can act on the submission yet, so it is still
            -- waiting for an editor.
            if _entry_person is null then
                insert into public.unmatched_assignments (venue, submission, role, name)
                values (_venueid, _new_submission_id, _entry_role, _entry_name);

                _row_roles := _row_roles || _entry_role;
                if _entry_priority = 0 then
                    _row_priority_zero := true;
                end if;

                _unmatched := _unmatched + 1;
                continue;
            end if;

            -- Seating is not a way to hand out a role. Priority-0 holders can approve
            -- any assignment on the submission, edit its author list and mark it done,
            -- and every seat is a claim on the venue's tokens, so the person must
            -- already hold the role.
            if not exists (
                select 1
                from public.volunteers v
                where v.roleid = _entry_role
                    and v.scholarid = _entry_person
                    and v.active
                    and v.accepted = 'accepted'
            ) then
                raise exception 'A named person must already be an accepted, active volunteer in that role';
            end if;

            insert into public.assignments (venue, submission, scholar, role, offer, approved)
            values (_venueid, _new_submission_id, _entry_person, _entry_role, false, true);

            _row_roles := _row_roles || _entry_role;
            if _entry_priority = 0 then
                _row_priority_zero := true;
                _row_editor_seated := true;
            end if;

            _seated := _seated + 1;
        end loop;

        -- The venue's editor is still seated, except on a row that named
        -- somebody for the editor role itself. Doing both would put two priority-0
        -- assignments on one submission, and marking a submission done pays every
        -- approved priority-0 assignment on it -- an editor's compensation per editor
        -- per paper.
        if _editor is not null and not _row_priority_zero then
            insert into public.assignments (venue, submission, scholar, role, offer, approved)
            values (_venueid, _new_submission_id, _editor, _editor_role, false, true);
            _seated := _seated + 1;
            _row_editor_seated := true;
        end if;

        -- A submission with nobody in the venue's top-priority role is waiting for an
        -- editor, and is flagged as such on the venue's submissions list. Counted per
        -- row rather than derived from _seated, which counts assignments: a row can
        -- carry two of them -- an associate editor named by the file and the venue's
        -- editor -- and subtracting one from the other would report nonsense.
        if not _row_editor_seated then
            _waiting := _waiting + 1;
        end if;

        -- Each row bills its submission type's cost.
        select submission_cost into _type_cost
        from public.submission_types
        where id = (_row->>'submission_type')::uuid;
        _mint_amount := _mint_amount + coalesce(_type_cost, 0);
    end loop;

    -- Who now holds what, counted by DISTINCT SUBMISSION rather than by assignment.
    -- The digest this feeds tells a scholar how many submissions they were given, and
    -- the two seating paths above are independently reachable on one row: the venue's
    -- editor, also named in the file for some other role, takes both seats and
    -- would otherwise be told two papers arrived when one did. That is the same hazard
    -- _waiting states above, which is why it is counted per row rather than derived
    -- from _seated. Derived here, after the loop, rather than incremented inside it:
    -- the rows are the answer, and counting them twice in two places is how the two
    -- numbers came to disagree.
    select coalesce(jsonb_object_agg(x.scholar::text, x.submissions), '{}'::jsonb)
        into _seated_by
    from (
        select a.scholar, count(distinct a.submission) as submissions
        from public.assignments a
        where a.submission = any(_submission_ids)
        group by a.scholar
    ) x;

    if _mint_amount > 0 then
        _tokens := array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_mint_amount]);

        insert into public.transactions (
            creator,
            from_scholar,
            from_venue,
            to_scholar,
            to_venue,
            tokens,
            currency,
            purpose,
            status
        ) values (
            _admin_id,
            null,
            null,
            null,
            _venueid,
            _tokens,
            _currency,
            coalesce(nullif(_import_note, ''), 'Mint to fund imported pre-launch submissions'),
            'proposed'
        ) returning id into _transaction_id;
    end if;

    return jsonb_build_object(
        'submission_ids', to_jsonb(_submission_ids),
        'transaction_id', _transaction_id,
        'mint_amount', _mint_amount,
        'editor', _editor,
        'seated', _seated,
        'seated_by', _seated_by,
        'waiting', _waiting,
        'unmatched', _unmatched,
        'skipped', _skipped
    );
end;
$function$;

--------------------------------------
-- _finish_submission: pay every uncompleted, approved priority-0 seat on a submission and mark
-- it done, attributing every transaction to _closer.
--
-- No caller checks: callers authorize first. mark_submission_done admits the seated editor
-- once nothing non-editor is outstanding; close_submissions admits a venue's admins and
-- top-role holders after removing what is outstanding. Never granted to clients.
--
-- A short reserve records one proposed mint for the whole shortfall and returns
-- 'insufficient' without flipping the status.
create or replace function public._finish_submission (
	_submission_id uuid,
	_closer uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid := _closer;
    _submission public.submissions;
    _venue public.venues;
    _editor_assignments jsonb;
    _total_amount integer := 0;
    _available integer;
    _shortfall integer;
    _mint_purpose text;
    _payment_purpose text;
    _mint_txn_id uuid;
    _payouts jsonb := '[]'::jsonb;
    _editor record;
    _token_ids uuid[];
    _txn_id uuid;
begin
    -- Locked, so two closes racing each other (a bulk close and the editor's Mark done)
    -- run one after the other and the second finds it done instead of paying again.
    select * into _submission from public.submissions where id = _submission_id for update;
    if not found then
        raise exception 'Submission not found';
    end if;
    if _submission.status = 'done' then
        raise exception 'Submission is already done';
    end if;

    select * into _venue from public.venues where id = _submission.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    -- Gather priority-0 assignments that still need compensation, along
    -- with their per-(role, submission_type) compensation amounts.
    select jsonb_agg(
        jsonb_build_object(
            'assignment_id', a.id,
            'role_id', r.id,
            'role_name', r.name,
            'scholar_id', a.scholar,
            'amount', public._assignment_pay(a.id)
        ) order by a.id
    ) into _editor_assignments
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.submission = _submission_id
      and a.approved
      and not a.completed
      and r.priority = 0;

    -- Validate compensation is configured for every uncompleted editor
    -- assignment. We refuse to mark done with a partial editor payout.
    if exists (
        select 1 from jsonb_array_elements(coalesce(_editor_assignments, '[]'::jsonb)) e
        where (e->>'amount') is null
    ) then
        raise exception 'No compensation amount is configured for one or more editor roles on this submission';
    end if;

    -- Sum the total tokens needed for all editor payouts.
    select coalesce(sum((e->>'amount')::integer), 0) into _total_amount
    from jsonb_array_elements(coalesce(_editor_assignments, '[]'::jsonb)) e;

    if _total_amount > 0 then
        -- Check venue reserve in the venue's currency.
        select count(*) into _available from public.tokens
            where venue = _submission.venue and currency = _venue.currency;

        if _available < _total_amount then
            _shortfall := _total_amount - _available;
            _mint_purpose := replace(
                replace(
                    replace(
                        replace(_mint_purpose_template, '{amount}', _total_amount::text),
                        '{role}', 'editor'
                    ),
                    '{title}', _submission.title
                ),
                '{shortfall}', _shortfall::text
            );

            -- Record a proposed mint covering the entire shortfall so a
            -- minter has a pre-explained item to approve. Do NOT flip
            -- status -- the editor must retry mark_submission_done after
            -- the mint is approved.
            insert into public.transactions (
                creator, from_scholar, from_venue, to_scholar, to_venue,
                tokens, currency, purpose, status
            ) values (
                _caller, null, null, null, _submission.venue,
                array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
                _venue.currency, _mint_purpose, 'proposed'
            ) returning id into _mint_txn_id;

            return jsonb_build_object(
                'status', 'insufficient',
                'shortfall', _shortfall,
                'total_amount', _total_amount,
                'mint_transaction_id', _mint_txn_id,
                'venue_id', _submission.venue,
                'venue_title', _venue.title,
                'currency_id', _venue.currency,
                'submission_id', _submission_id
            );
        end if;

        -- We can cover all editor payouts. Compensate each one atomically.
        for _editor in
            select
                (e->>'assignment_id')::uuid as assignment_id,
                (e->>'role_id')::uuid as role_id,
                (e->>'role_name') as role_name,
                (e->>'scholar_id')::uuid as scholar_id,
                (e->>'amount')::integer as amount
            from jsonb_array_elements(_editor_assignments) e
        loop
            _payment_purpose := replace(
                replace(_payment_purpose_template, '{role}', _editor.role_name),
                '{title}', _submission.title
            );

            -- Per editor, not once for the call: each payout is its own
            -- transaction, so one GUC for the whole function would file every
            -- movement under the last editor's id. Set before the move, because
            -- the token_events trigger reads app.txn at the moment of each write.
            _txn_id := gen_random_uuid();
            perform set_config('app.txn', _txn_id::text, true);

            -- Take this editor's payout under lock and move it. The reserve check
            -- above covered the whole payout run, but each editor draws from the
            -- same reserve in turn, so a concurrent payout can still make a later
            -- editor short -- RR003 rolls the whole run back rather than paying
            -- some editors and silently skipping others.
            _token_ids := public._move_tokens(
                _venue.currency, null, _submission.venue, _editor.scholar_id, null,
                _editor.amount, 'Insufficient tokens to compensate this submission''s editors'
            );

            insert into public.transactions (
                id, creator, from_scholar, from_venue, to_scholar, to_venue,
                tokens, currency, purpose, status, submission
            ) values (
                _txn_id, _caller, null, _submission.venue, _editor.scholar_id, null,
                _token_ids, _venue.currency, _payment_purpose, 'approved', _submission.id
            );

            perform set_config('app.txn', '', true);

            update public.assignments set completed = true where id = _editor.assignment_id;

            _payouts := _payouts || jsonb_build_object(
                'transaction_id', _txn_id,
                'scholar_id', _editor.scholar_id,
                'role_name', _editor.role_name,
                'amount', _editor.amount
            );
        end loop;
    end if;

    -- Flip the status. This is the only path that can write status='done'
    -- or completed_at, because the application layer's UPDATE privilege on
    -- those columns is revoked above.
    update public.submissions
        set status = 'done', completed_at = now()
        where id = _submission_id;

    return jsonb_build_object(
        'status', 'completed',
        'submission_id', _submission_id,
        'venue_id', _submission.venue,
        'currency_id', _venue.currency,
        'total_amount', _total_amount,
        'payouts', _payouts
    );
end;
$function$;

alter function public._finish_submission (uuid, uuid, text, text) OWNER to "postgres";

revoke
execute on function public._finish_submission (uuid, uuid, text, text)
from
	public,
	anon,
	authenticated;

-- _undecided: whether a paper reviewed here is still waiting for its outcome. Closing it would end its
-- review without its authors hearing anything.
create or replace function public._undecided (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.status = 'reviewing' and s.stage in ('submitted', 'returned', 'checked')
	);
$$;

alter function public._undecided (uuid) OWNER to "postgres";

revoke
execute on function public._undecided (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

--------------------------------------
-- RPC: the editor's "mark done". Authorization and the blocker check live here; paying the
-- editors and flipping the status live in public._finish_submission, which the bulk close
-- (public.close_submissions) shares, so there is one definition of how an editor is paid.
create or replace function public.mark_submission_done (
	_submission_id uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _submission public.submissions;
    _venue public.venues;
    _blockers jsonb;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    -- Locked, so two closes racing each other (a bulk close and the editor's Mark done)
    -- run one after the other and the second finds it done instead of paying again.
    select * into _submission from public.submissions where id = _submission_id for update;
    if not found then
        raise exception 'Submission not found';
    end if;
    if _submission.status = 'done' then
        raise exception 'Submission is already done';
    end if;

    select * into _venue from public.venues where id = _submission.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    -- Authorize: caller must hold an approved priority-0 assignment on this
    -- submission. Venue admin alone is insufficient -- they must also be
    -- assigned as the editor to make the completion (and self-compensation)
    -- decision.
    if not exists (
        select 1
        from public.assignments a
        join public.roles r on r.id = a.role
        where a.submission = _submission_id
          and a.scholar = _caller
          and a.approved
          and r.priority = 0
    ) then
        raise exception 'Only an approved editor (priority-0) can mark this submission done';
    end if;

    -- An editor seated on a submission they wrote or have a conflict with does not get to
    -- finish it, or to be paid for editing it.
    if public.is_recused(_submission_id) then
        raise exception 'You wrote this submission or have a conflict with it, so another editor must finish it'
            using errcode = '42501';
    end if;

    if public._undecided(_submission_id) then
        raise exception 'This paper needs a decision before it is closed' using errcode = 'RR105';
    end if;

    -- Find blockers: any non-editor (priority > 0) assignment that is
    -- approved but not yet completed. These must be completed individually
    -- (via complete_assignment) before the submission can be marked done.
    select jsonb_agg(
        jsonb_build_object(
            'assignment_id', a.id,
            'role_id', r.id,
            'role_name', r.name,
            'scholar_id', a.scholar
        )
    ) into _blockers
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.submission = _submission_id
      and a.approved
      and not a.completed
      and r.priority > 0;

    if _blockers is not null then
        return jsonb_build_object(
            'status', 'blocked',
            'blockers', _blockers
        );
    end if;

    return public._finish_submission(
        _submission_id, _caller, _payment_purpose_template, _mint_purpose_template
    );
end;
$function$;

revoke
execute on function public.mark_submission_done (uuid, text, text)
from
	public,
	anon;

grant
execute on function public.mark_submission_done (uuid, text, text) to authenticated;

--------------------------------------
-- close_submission: settle every outstanding assignment and mark the submission done, in
-- one step.
--
-- mark_submission_done refuses while any approved non-editor assignment is uncompensated,
-- and compensation is pull-based: it waits on each reviewer following the link in the
-- decision email and requesting it. A reviewer who never does held the submission open
-- indefinitely, and the editor -- who sent the decision in the reviewing platform, not
-- here -- had no prompt to come back. This lets the editor close it out when they do come
-- back, saying for each outstanding assignment whether the work was done (pay it) or not
-- (remove it).
--
-- _pay and _remove must together name exactly the outstanding assignments, with no
-- overlap, so a page loaded before another assignment was approved cannot close over it
-- unseen. The reserve is checked against the whole payout -- reviewers and editors -- up
-- front, so a short reserve proposes one mint for the whole shortfall and pays nobody,
-- rather than paying some and leaving the rest for a retry.
--
-- Each payment goes through complete_assignment and the final step through
-- mark_submission_done, so authorization, transaction attribution and the status flip have
-- one definition each. Anything they report other than success rolls the whole close back.
create or replace function public.close_submission (
	_submission_id uuid,
	_pay uuid[],
	_remove uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _submission public.submissions;
    _venue public.venues;
    _pay_ids uuid[] := coalesce(_pay, '{}');
    _remove_ids uuid[] := coalesce(_remove, '{}');
    _outstanding uuid[];
    _total_amount integer;
    _unpriced boolean;
    _available integer;
    _shortfall integer;
    _mint_txn_id uuid;
    _assignment record;
    _result jsonb;
    _payouts jsonb := '[]'::jsonb;
    _removed jsonb := '[]'::jsonb;
    _done jsonb;
    _emailed jsonb;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    -- Locked, so two closes racing each other (a bulk close and the editor's Mark done)
    -- run one after the other and the second finds it done instead of paying again.
    select * into _submission from public.submissions where id = _submission_id for update;
    if not found then
        raise exception 'Submission not found';
    end if;
    if _submission.status = 'done' then
        raise exception 'Submission is already done';
    end if;

    select * into _venue from public.venues where id = _submission.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    -- The same authorization as mark_submission_done, checked here too so a caller who
    -- could not close the submission learns nothing from the checks below.
    if not exists (
        select 1
        from public.assignments a
        join public.roles r on r.id = a.role
        where a.submission = _submission_id
          and a.scholar = _caller
          and a.approved
          and r.priority = 0
    ) then
        raise exception 'Only an approved editor (priority-0) can close this submission';
    end if;

    -- An editor seated on a submission they wrote or have a conflict with does not get to
    -- finish it, or to be paid for editing it.
    if public.is_recused(_submission_id) then
        raise exception 'You wrote this submission or have a conflict with it, so another editor must finish it'
            using errcode = '42501';
    end if;

    if public._undecided(_submission_id) then
        raise exception 'This paper needs a decision before it is closed' using errcode = 'RR105';
    end if;

    -- The outstanding assignments: mark_submission_done's blockers.
    select coalesce(array_agg(a.id), '{}') into _outstanding
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.submission = _submission_id
      and a.approved
      and not a.completed
      and r.priority > 0;

    -- A review is answered on its own terms, not by whether its writer is paid. Once a decision is
    -- released it has gone to the authors, so paying for it is the only answer left, and accepts it.
    if exists (
        select from unnest(_outstanding) as seat
        where public._awaits_answer(seat) and not (_submission.stage is not distinct from 'decided' and seat = any(_pay_ids))
    ) then
        raise exception 'A review has to be accepted or withheld first' using errcode = 'RR094';
    end if;

    if _pay_ids && _remove_ids then
        raise exception 'An assignment cannot be both paid and removed';
    end if;
    if not (
        (_pay_ids || _remove_ids) @> _outstanding
        and _outstanding @> (_pay_ids || _remove_ids)
        and cardinality(_pay_ids || _remove_ids) = cardinality(_outstanding)
    ) then
        raise exception 'The assignments to pay and remove must be exactly the outstanding ones; reload and try again';
    end if;
    -- Before the reserve is checked, so no mint is proposed for work that can't be paid for.
    if exists (select from unnest(_pay_ids) as seat where public._owes_review(seat)) then
        raise exception 'Someone being paid has not submitted a review' using errcode = 'RR095';
    end if;

    -- Everything this close pays: the assignments being paid, then the editors. _pay is a
    -- subset of the outstanding assignments, so every id in it is on this submission.
    -- Sized as if the seats being removed were already gone, since they are removed before
    -- anyone is paid: in a role whose holders share pay, a removed seat takes no share.
    select coalesce(sum(public._assignment_pay_excluding(a.id, _remove_ids)), 0),
        coalesce(bool_or(public._assignment_pay_excluding(a.id, _remove_ids) is null), false)
    into _total_amount, _unpriced
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.id = any(_pay_ids)
       or (a.submission = _submission_id and a.approved and not a.completed and r.priority = 0);
    if _unpriced then
        raise exception 'No compensation amount is configured for one or more roles on this submission';
    end if;

    select count(*) into _available from public.tokens
        where venue = _submission.venue and currency = _venue.currency;

    if _available < _total_amount then
        _shortfall := _total_amount - _available;
        insert into public.transactions (
            creator, from_scholar, from_venue, to_scholar, to_venue,
            tokens, currency, purpose, status
        ) values (
            _caller, null, null, null, _submission.venue,
            array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
            _venue.currency,
            replace(
                replace(
                    replace(
                        replace(_mint_purpose_template, '{amount}', _total_amount::text),
                        '{role}', 'editor'
                    ),
                    '{title}', _submission.title
                ),
                '{shortfall}', _shortfall::text
            ),
            'proposed'
        ) returning id into _mint_txn_id;

        return jsonb_build_object(
            'status', 'insufficient',
            'shortfall', _shortfall,
            'total_amount', _total_amount,
            'mint_transaction_id', _mint_txn_id,
            'venue_id', _submission.venue,
            'venue_title', _venue.title,
            'currency_id', _venue.currency,
            'submission_id', _submission_id
        );
    end if;

    -- Remove first: an assignment the editor says was not done is not someone the
    -- approver may pay, and must not be left behind to block the status flip.
    -- Who was removed, and from what, travels back so the caller can tell each of them:
    -- losing pay for work they may believe they did is not something to learn by silence.
    for _assignment in
        select a.id, a.role, a.scholar, r.name as role_name
        from public.assignments a join public.roles r on r.id = a.role
        where a.id = any(_remove_ids)
    loop
        if not public.can_approve_assignment(_submission_id, _assignment.role) then
            raise exception 'You are not authorized to remove this assignment';
        end if;
        delete from public.assignments where id = _assignment.id;
        -- Told here, because once the seat is gone nothing shows that they had one, so
        -- send_venue_email could not tell whether the caller may write to them. Not of one's own
        -- seat. Null messages mean the caller tells them itself, as it did before #328.
        _emailed := '[]'::jsonb;
        if _messages is not null and _assignment.scholar <> _caller then
            perform public._use_messages(
                case when _messages ? 'AssignmentClosedUnpaid'
                    then jsonb_build_object('AssignmentClosedUnpaid', _messages -> 'AssignmentClosedUnpaid')
                    else '{}'::jsonb end,
                array['AssignmentClosedUnpaid'], _caller
            );
            select public.queue_email(
                'AssignmentClosedUnpaid',
                array[
                    coalesce(s.name, ''), coalesce(s.email, ''), _assignment.role_name,
                    coalesce(_submission.title, ''), _venue.title, coalesce(_venue.slug, _venue.id::text)
                ],
                array[_assignment.scholar], null, _submission.venue, null
            ) into _emailed
            from public.scholars s where s.id = _caller;
            perform public._use_messages(null, '{}', null);
        end if;
        _removed := _removed || jsonb_build_object(
            'scholar_id', _assignment.scholar,
            'role_name', _assignment.role_name,
            'emailed', _emailed
        );
    end loop;

    for _assignment in
        select a.id from public.assignments a where a.id = any(_pay_ids) order by a.id
    loop
        perform public._accept_waiting(_assignment.id);
        _result := public.complete_assignment(
            _assignment.id, _payment_purpose_template, _mint_purpose_template
        );
        if _result->>'status' <> 'transferred' then
            raise exception 'Insufficient tokens to compensate this submission'
                using errcode = 'RR003';
        end if;
        _payouts := _payouts || jsonb_build_object(
            'transaction_id', _result->'transaction_id',
            'scholar_id', _result->'scholar_id',
            'role_name', _result->'role_name',
            'amount', _result->'amount'
        );
    end loop;

    _done := public.mark_submission_done(
        _submission_id, _payment_purpose_template, _mint_purpose_template
    );
    if _done->>'status' <> 'completed' then
        raise exception 'Insufficient tokens to compensate this submission''s editors'
            using errcode = 'RR003';
    end if;

    return jsonb_build_object(
        'status', 'completed',
        'submission_id', _submission_id,
        'venue_id', _submission.venue,
        'currency_id', _venue.currency,
        'total_amount', _total_amount,
        'payouts', _payouts || coalesce(_done->'payouts', '[]'::jsonb),
        'removed', _removed
    );
end;
$function$;

revoke
execute on function public.close_submission (uuid, uuid[], uuid[], text, text, jsonb)
from
	public,
	anon;

grant
execute on function public.close_submission (uuid, uuid[], uuid[], text, text, jsonb) to authenticated;

--------------------------------------
-- Bulk actions on a venue's submissions, chosen from the submissions list's selection.
--
-- Who may: the venue's admins and the holders of its priority-0 role, the same people who
-- may import and assign from a list, since they are the ones managing the whole queue.
-- None of these requires being seated on each submission: a backlog arrives with nobody
-- seated, and an editor-in-chief clearing papers decided in the reviewing system, or
-- rows that should never have been imported, would otherwise have to seat themselves on
-- each one first.
--
-- Each takes submission ids, skips any it may not act on, and returns one row per distinct
-- id, { submission, externalid, verdict }. Verdicts every action shares:
--   missing   not a submission at this venue
--   recused   the caller wrote it or is conflicted on it
-- and each action's own, listed above it.
-- The shared gate: signed in, and an admin or top-role holder at the venue.
create or replace function public._authorize_bulk_submissions (_venue uuid) returns uuid language plpgsql security definer stable
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	if not (public.isAdmin(_venue) or public.isPriorityZero(_venue)) then
		raise exception 'Only venue admins and editors can act on submissions in bulk'
			using errcode = '42501';
	end if;
	return _caller;
end;
$$;

alter function public._authorize_bulk_submissions (uuid) OWNER to "postgres";

revoke
execute on function public._authorize_bulk_submissions (uuid)
from
	public,
	anon,
	authenticated;

-- _tell_closed: email everyone a submission closed in bulk concerns: whoever was paid, whoever
-- was removed unpaid, and its authors. `_messages` has the wording of any changed for this once;
-- several submissions share it, each filled in with its own details. Returns each email's event,
-- details and recipients.
create or replace function public._tell_closed (
	_submission uuid,
	_payouts jsonb,
	_removed jsonb,
	_messages jsonb,
	_closer uuid
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_title text;
	_authors uuid[];
	_venue uuid;
	_venue_title text;
	_path text;
	_told jsonb := '[]'::jsonb;
	_email record;
begin
	select coalesce(s.title, ''), s.authors, v.id, coalesce(v.title, ''), coalesce(v.slug, v.id::text)
	into _title, _authors, _venue, _venue_title, _path
	from public.submissions s join public.venues v on v.id = s.venue
	where s.id = _submission;

	perform public._use_messages(
		_messages, array['WorkCompensated', 'AssignmentClosedUnpaid', 'SubmissionDone'], _closer
	);
	for _email in
		select 'WorkCompensated' as event, array[(p ->> 'scholar_id')::uuid] as scholars,
			array[coalesce(p ->> 'role_name', ''), p ->> 'amount', _path, _submission::text] as args
		from jsonb_array_elements(coalesce(_payouts, '[]'::jsonb)) p
		union all
		-- Not of one's own seat.
		select 'AssignmentClosedUnpaid', array[(r ->> 'scholar_id')::uuid],
			array[coalesce(c.name, ''), coalesce(c.email, ''), coalesce(r ->> 'role_name', ''), _title, _venue_title, _path]
		from jsonb_array_elements(_removed) r, public.scholars c
		where c.id = _closer and (r ->> 'scholar_id')::uuid <> _closer
		union all
		select 'SubmissionDone', _authors, array[_title, _venue_title, _path, _submission::text]
		where cardinality(_authors) > 0
	loop
		_told := _told || jsonb_build_object(
			'event', _email.event,
			'args', to_jsonb(_email.args),
			'recipients', public.queue_email(_email.event, _email.args, _email.scholars, null, _venue, null)
		);
	end loop;
	perform public._use_messages(null, '{}', null);
	return _told;
end;
$$;

alter function public._tell_closed (uuid, jsonb, jsonb, jsonb, uuid) OWNER to "postgres";

revoke
execute on function public._tell_closed (uuid, jsonb, jsonb, jsonb, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- bulk_emails: what closing or refunding these submissions would send, for showing before it is
-- done (#328): each email, how many of it, and the details of the first. `_action` is
-- closePayEditors, closePayNobody or refund.
--
-- It says how many, not to whom: someone who runs the venue may have no part in these papers.
-- Submissions the action would leave alone are left out, as are people who can't be emailed. A
-- hint, since anything may change before the action, which checks everything again.
create or replace function public.bulk_emails (_venue uuid, _submissions uuid[], _action text) returns table (event text, count integer, args jsonb) language plpgsql security definer stable
set
	search_path='' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
begin
	return query
	with open as (
		select s.*, v.title as venue_title, coalesce(v.slug, v.id::text) as path
		from public.submissions s
		join public.venues v on v.id = s.venue
		where s.venue = _venue and s.id = any(_submissions)
			and not (_caller = any(s.authors)) and not public.isConflicted(s.id)
	),
	closing as (
		select o.* from open o
		where _action in ('closePayEditors', 'closePayNobody') and o.status <> 'done' and not public._undecided(o.id)
			and not exists (
				select from public.assignments a
				where a.submission = o.id and a.approved and not a.completed and public._awaits_answer(a.id)
			)
			and not (_action = 'closePayEditors' and exists (
				select from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = o.id and a.approved and not a.completed and r.priority = 0
					and public._assignment_pay(a.id) is null
			))
	),
	seats as (
		select a.id, a.scholar, r.name as role, r.priority = 0 and _action = 'closePayEditors' as paid,
			c.id as submission, c.title, c.venue_title, c.path
		from closing c
		join public.assignments a on a.submission = c.id and a.approved and not a.completed
		join public.roles r on r.id = a.role
	),
	refunding as (
		select o.* from open o
		where _action = 'refund' and coalesce(o.stage not in ('rejected', 'withdrawn', 'decided'), true)
			and not exists (select from public.assignments a where a.submission = o.id and a.completed)
	),
	refunds as (
		select f.id, f.title, f.externalid, f.path, t.from_scholar as scholar,
			sum(case when t.status = 'approved' and t.to_venue = _venue then public._live_amount(t.currency, t.amount) else 0 end) as amount
		from refunding f
		join public.transactions t on t.id = any(f.transactions)
		where t.from_scholar = any(f.authors) and (
			t.status = 'proposed' or (t.status = 'approved' and t.to_venue = _venue and t.amount > 0)
		)
		group by f.id, f.title, f.externalid, f.path, t.from_scholar
	),
	mail as (
		select 1 as n, 'WorkCompensated' as event, x.scholar, x.submission,
			array[x.role, public._assignment_pay(x.id)::text, x.path, x.submission::text] as args
		from seats x where x.paid
		union all
		select 2, 'AssignmentClosedUnpaid', x.scholar, x.submission,
			array[coalesce(me.name, ''), coalesce(me.email, ''), x.role, coalesce(x.title, ''), x.venue_title, x.path]
		from seats x, public.scholars me
		where not x.paid and me.id = _caller and x.scholar <> _caller
		union all
		select 3, 'SubmissionDone', author, c.id,
			array[coalesce(c.title, ''), c.venue_title, c.path, c.id::text]
		from closing c, unnest(c.authors) author
		union all
		select 4, 'SubmissionRefunded', f.scholar, f.id,
			array[coalesce(nullif(btrim(f.title), ''), 'a submission'), f.externalid, f.amount::text, f.path]
		from refunds f
	)
	select m.event, count(*)::integer, (array_agg(to_jsonb(m.args) order by m.submission, m.scholar))[1]
	from mail m
	join public.scholars sc on sc.id = m.scholar
	where sc.email is not null and public.notification_allowed(sc.id, m.event)
	group by m.event, m.n
	order by m.n;
end;
$$;

alter function public.bulk_emails (uuid, uuid[], text) OWNER to "postgres";

revoke
execute on function public.bulk_emails (uuid, uuid[], text)
from
	public,
	anon,
	service_role;

grant
execute on function public.bulk_emails (uuid, uuid[], text) to authenticated;

-- close_submissions: close many submissions out at once.
--
-- Every approved, uncompleted non-editor seat is removed unpaid, as the per-submission
-- close-out does for a seat its editor says was not done. With _pay_editors, the editor
-- seats are then paid exactly as mark_submission_done pays them (public._finish_submission);
-- without it, they are removed too and nobody is paid -- for papers decided elsewhere, or
-- that never belonged here. Unapproved offers and claims are left alone: a claim can still be
-- approved after a submission is done.
--
-- The reserve is checked once for the whole batch, so a shortfall proposes one mint, closes
-- nothing, and returns 'insufficient'. _mint_purpose_template takes {amount}, {count} and
-- {shortfall}.
--
-- Own verdicts:
--   done      already done
--   undecided  it is reviewed here, and its authors haven't been sent a decision
--   unanswered  a review of it is still to be accepted or withheld
--   unpriced  paying editors, and an editor seat has no compensation configured
--   closed    closed; the row also carries `payouts` and `removed`, so the caller can tell
--             each person, as close_submission's caller does
create or replace function public.close_submissions (
	_venue uuid,
	_submissions uuid[],
	_pay_editors boolean,
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_v public.venues;
	_id uuid;
	_s public.submissions;
	_verdict text;
	_closing uuid[] := array[]::uuid[];
	_rows jsonb := '[]'::jsonb;
	_total integer := 0;
	_available integer;
	_shortfall integer;
	_mint uuid;
	_seat record;
	_removed jsonb;
	_done jsonb;
	_emailed jsonb;
begin
	select * into _v from public.venues where id = _venue;
	if not found then
		raise exception 'Venue not found';
	end if;
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		-- Locked, so a close-out on the same paper in another session cannot interleave.
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif public._undecided(_s.id) then
			_verdict := 'undecided';
		elsif exists (
			select from public.assignments a
			where a.submission = _s.id and a.approved and not a.completed and public._awaits_answer(a.id)
		) then
			_verdict := 'unanswered';
		elsif _pay_editors and exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _s.id and a.approved and not a.completed and r.priority = 0
				and public._assignment_pay(a.id) is null
		) then
			_verdict := 'unpriced';
		else
			_verdict := null;
			_closing := _closing || _s.id;
		end if;

		if _verdict is not null then
			_rows := _rows || jsonb_build_object(
				'submission', _id,
				'externalid', case when _verdict <> 'missing' then _s.externalid end,
				'verdict', _verdict
			);
		end if;
	end loop;

	if _pay_editors and cardinality(_closing) > 0 then
		select coalesce(sum(public._assignment_pay(a.id)), 0) into _total
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = any(_closing) and a.approved and not a.completed and r.priority = 0;

		select count(*) into _available from public.tokens
			where venue = _venue and currency = _v.currency;

		if _available < _total then
			_shortfall := _total - _available;
			insert into public.transactions (
				creator, from_scholar, from_venue, to_scholar, to_venue,
				tokens, currency, purpose, status
			) values (
				_caller, null, null, null, _venue,
				array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
				_v.currency,
				replace(
					replace(
						replace(_mint_purpose_template, '{amount}', _total::text),
						'{count}', cardinality(_closing)::text
					),
					'{shortfall}', _shortfall::text
				),
				'proposed'
			) returning id into _mint;

			return jsonb_build_object(
				'status', 'insufficient',
				'shortfall', _shortfall,
				'total_amount', _total,
				'mint_transaction_id', _mint,
				'venue_id', _venue,
				'venue_title', _v.title,
				'currency_id', _v.currency,
				'rows', _rows
			);
		end if;
	end if;

	foreach _id in array _closing
	loop
		_removed := '[]'::jsonb;
		for _seat in
			select a.id, a.scholar, r.name as role_name
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _id and a.approved and not a.completed
				and (r.priority > 0 or not _pay_editors)
			order by a.id
		loop
			delete from public.assignments where id = _seat.id;
			_removed := _removed || jsonb_build_object(
				'scholar_id', _seat.scholar,
				'role_name', _seat.role_name
			);
		end loop;

		_done := public._finish_submission(
			_id, _caller, _payment_purpose_template, _mint_purpose_template
		);
		if _done->>'status' <> 'completed' then
			raise exception 'Insufficient tokens to compensate these submissions'' editors'
				using errcode = 'RR003';
		end if;

		-- Told here rather than by the caller, who runs the venue but may have no part in the
		-- paper, which send_venue_email asks for. Null messages mean the caller tells them
		-- itself, as it did before #328.
		_emailed := '[]'::jsonb;
		if _messages is not null then
			_emailed := public._tell_closed(_id, _done->'payouts', _removed, _messages, _caller);
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', (select externalid from public.submissions where id = _id),
			'verdict', 'closed',
			'payouts', coalesce(_done->'payouts', '[]'::jsonb),
			'removed', _removed,
			'emailed', _emailed
		);
	end loop;

	return jsonb_build_object(
		'status', 'completed',
		'venue_id', _venue,
		'currency_id', _v.currency,
		'rows', _rows
	);
end;
$$;

alter function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb) OWNER to "postgres";

revoke
execute on function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb)
from
	public,
	anon;

grant
execute on function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb) to authenticated;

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
		elsif _open and _s.stage = 'rejected' then
			_verdict := 'rejected';
		elsif _open and _s.stage = 'decided' then
			_verdict := 'decided';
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

alter function public.set_submissions_open_to_volunteers (uuid, uuid[], boolean) OWNER to "postgres";

revoke
execute on function public.set_submissions_open_to_volunteers (uuid, uuid[], boolean)
from
	public,
	anon;

grant
execute on function public.set_submissions_open_to_volunteers (uuid, uuid[], boolean) to authenticated;

-- delete_submissions: remove submissions that should not be here at all -- rows an import
-- brought in by mistake, or papers the venue does not handle.
--
-- Only a submission nothing has been charged or paid on: no author charge still standing
-- (approved or proposed; a declined one moved nothing), and no completed assignment, which
-- is a payout. Deleting one of those would leave tokens moved, or about to be, for a paper
-- the venue no longer has. Its assignments, unmatched assignments and thanks go with it, and
-- a later round's link to it is cleared; its conflicts are deleted here, since that foreign
-- key does not cascade.
--
-- Own verdicts:
--   decided   its authors were sent a decision, which goes with it
--   charged   an author charge on it is approved or still proposed
--   paid      someone has been paid for work on it
--   deleted   gone
create or replace function public.delete_submissions (_venue uuid, _submissions uuid[]) returns jsonb language plpgsql security definer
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
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _s.stage = 'decided' then
			_verdict := 'decided';
		elsif exists (
			select 1 from public.transactions t
			where t.id = any(_s.transactions) and t.status <> 'declined'
		) then
			_verdict := 'charged';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		else
			delete from public.conflicts where submissionid = _id;
			delete from public.submissions where id = _id;
			_verdict := 'deleted';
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

alter function public.delete_submissions (uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.delete_submissions (uuid, uuid[])
from
	public,
	anon;

grant
execute on function public.delete_submissions (uuid, uuid[]) to authenticated;

-- _refund_authors: give a submission's authors back what they paid for it, less `_keep` tokens the
-- venue keeps (_kept_shares), each approved charge as a transaction of its own, and decline each
-- charge still awaiting approval. Returns what each author charged gets back, by scholar. Raises
-- RR003 when the reserve cannot cover it.
--
-- Without _pay the refunds are only proposed, for an admin of the venue to approve once its
-- reserve can cover them. They list the tokens that were paid, though approving one moves
-- whichever tokens the reserve has: placeholders would ask for new ones to be minted.
--
-- The caller has authorized this and holds the submission's lock.
create or replace function public._refund_authors (
	_submission uuid,
	_by uuid,
	_purpose text,
	_reason text,
	_pay boolean,
	_keep integer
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
	_kept jsonb;
	_refunded jsonb := '{}'::jsonb;
begin
	select * into _s from public.submissions where id = _submission;
	select coalesce(jsonb_object_agg(k.transaction, k.kept), '{}'::jsonb) into _kept
	from public._kept_shares(_submission, _keep) k;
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
			_amount := public._live_amount(_t.currency, _t.amount) - (_kept ->> _t.id::text)::integer;
			if _amount > 0 then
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
			end if;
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

alter function public._refund_authors (uuid, uuid, text, text, boolean, integer) OWNER to "postgres";

revoke
execute on function public._refund_authors (uuid, uuid, text, text, boolean, integer)
from
	public,
	anon,
	authenticated,
	service_role;

-- refund_submissions: take submissions out of RR and give their authors back what they paid.
--
-- For submissions that should never have been here -- a special issue that settled on not
-- charging after some authors had paid, say. delete_submissions refuses anything charged, and
-- an editor sending tokens back by hand from the Transactions page left the submission still
-- charged and the transfer tied to nothing. Here each approved charge is returned from the
-- venue's reserve to its author as a transaction of its own, each charge still awaiting
-- approval is declined, every author charged is told, and the submission is deleted as
-- delete_submissions deletes it.
--
-- Own verdicts:
--   paid      someone has been paid for work on it; those tokens have left the reserve
--   withdrawn its authors withdrew it, which settled its payments
--   rejected  an editor rejected it, which settled them too
--   decided   its authors were sent a decision, which would be deleted with it
--   short     the reserve cannot cover its refunds, so nothing about it changed
--   refunded  returned and gone
create or replace function public.refund_submissions (
	_venue uuid,
	_submissions uuid[],
	_purpose_template text,
	_messages jsonb default null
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
	-- One wording for every author told, written for this once (#328).
	perform public._use_messages(_messages, array['SubmissionRefunded'], _caller);

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _s.stage = 'rejected' then
			-- reject_submission has already returned its payments, or settled that they stay.
			_verdict := 'rejected';
		elsif _s.stage = 'decided' then
			_verdict := 'decided';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		elsif _s.stage = 'withdrawn' then
			-- Likewise withdraw_submission.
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
					_id, _caller, _purpose, 'The submission was withdrawn and its payments returned.', true, 0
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
	perform public._use_messages(null, '{}', null);

	return jsonb_build_object('rows', _rows);
end;
$$;

alter function public.refund_submissions (uuid, uuid[], text, jsonb) OWNER to "postgres";

revoke
execute on function public.refund_submissions (uuid, uuid[], text, jsonb)
from
	public,
	anon;

grant
execute on function public.refund_submissions (uuid, uuid[], text, jsonb) to authenticated;
