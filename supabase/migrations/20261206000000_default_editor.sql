-- A venue's default editor, and handing a submission to another editor when its
-- editor declares a conflict.
--
-- 1. venues.default_editor: the editor seated on each new submission when several could take
--    it, validated by a trigger (RR030).
-- 2. public._choose_editor: the one definition of who is seated. create_submission and
--    bulk_import_submissions now call it, which also stops an editor who is an author from
--    keeping the venue's only other editor from being seated.
-- 3. The conflicts INSERT policy's volunteer branch now requires the conflict to be the
--    caller's own. Before, any volunteer could record a conflict for any other volunteer, and
--    with (4) that would unseat an editor.
-- 4. An AFTER INSERT trigger on conflicts steps a seated editor down and hands the submission
--    on, queuing the emails itself.
-- 5. Notification seeds for the new SubmissionEditorConflicted email.

alter table public.venues
add column if not exists default_editor uuid default null references public.scholars (id) on delete set null;

create or replace function public.venue_default_editor_is_editor () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if new.default_editor is not null
		and new.default_editor is distinct from (case when tg_op = 'UPDATE' then old.default_editor end)
		and not exists (
			select 1
			from public.volunteers v
			join public.roles r on r.id = v.roleid
			where r.venueid = new.id
				and r.priority = 0
				and v.scholarid = new.default_editor
				and v.active
				and v.accepted = 'accepted'
		) then
		raise exception 'The default editor must be one of the venue''s editors' using errcode = 'RR030';
	end if;
	return new;
end;
$$;

alter function public.venue_default_editor_is_editor () OWNER to postgres;

revoke
execute on function public.venue_default_editor_is_editor ()
from
	public,
	anon,
	authenticated;

drop trigger if exists venue_default_editor_is_editor on public.venues;

create trigger venue_default_editor_is_editor
before insert or update of default_editor on public.venues for each row
execute function public.venue_default_editor_is_editor ();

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

	-- Seat the venue's editor, when public._choose_editor names one: its default editor, or
	-- the only editor who could take this submission. Otherwise nobody is seated, and the
	-- caller notifies the candidates instead.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_venue, _authors, _submission_id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, bid, approved)
		values (_venue, _submission_id, _editor, _editor_role, false, true);
	end if;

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

            insert into public.assignments (venue, submission, scholar, role, bid, approved)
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
            insert into public.assignments (venue, submission, scholar, role, bid, approved)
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

alter function public.bulk_import_submissions (uuid, jsonb, text) OWNER to "postgres";

revoke
execute on function public.bulk_import_submissions (uuid, jsonb, text)
from
	public,
	anon;

grant
execute on function public.bulk_import_submissions (uuid, jsonb, text) to authenticated;

drop policy if exists "admins and volunteers can create conflicts" on public.conflicts;

create policy "admins and volunteers can create conflicts" on "public"."conflicts" as permissive for insert to authenticated
with
	check (
		(
			public.isadmin (
				(
					select
						submissions.venue
					from
						public.submissions
					where
						(submissions.id=conflicts.submissionid)
				)
			)
			-- A volunteer declares their own conflicts, never someone else's. Declaring one
			-- also steps a seated editor down (see _hand_off_editor_on_conflict), so a
			-- conflict recorded in somebody else's name would unseat them.
			or (
				conflicts.scholarid=(
					select
						auth.uid ()
				)
				and exists (
					select
						volunteers.id,
						volunteers.scholarid,
						volunteers.roleid,
						volunteers.created_at,
						volunteers.expertise,
						volunteers.active,
						volunteers.accepted
					from
						public.volunteers
					where
						(
							(volunteers.scholarid=conflicts.scholarid)
							and (
								volunteers.roleid in (
									select
										roles.id
									from
										public.roles
									where
										(
											roles.venueid=(
												select
													submissions.venue
												from
													public.submissions
												where
													(submissions.id=conflicts.submissionid)
											)
										)
								)
							)
						)
				)
			)
		)
	);

create or replace function public._hand_off_editor_on_conflict () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_submission record;
	_removed integer;
	_role_name text;
	_editor uuid;
	_editor_role uuid;
	_caller uuid := (select auth.uid());
begin
	select s.id, s.venue, s.title, s.authors, s.status, v.title as venue_title, coalesce(v.slug, v.id::text) as venue_path, v.admins
	into _submission
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = new.submissionid;

	if _submission.id is null or _submission.status = 'done' then
		return new;
	end if;

	with gone as (
		delete from public.assignments a
		using public.roles r
		where a.submission = new.submissionid
			and a.scholar = new.scholarid
			and r.id = a.role
			and r.priority = 0
			and a.approved
			and not a.completed
		returning r.name
	)
	select count(*), max(gone.name) into _removed, _role_name from gone;

	if _removed = 0 then
		return new;
	end if;

	-- The new conflict row is already visible here, so the departing editor is not eligible.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_submission.venue, _submission.authors, _submission.id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, bid, approved)
		values (_submission.venue, _submission.id, _editor, _editor_role, false, true);

		-- Consequential: an assignment, so never silenced.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionHandedOff',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.id = _editor and sc.email is not null;
	else
		-- Everyone who could take it on: the venue's editors and admins, except the editor who
		-- stepped down, the authors, and anyone else conflicted with it.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionEditorConflicted',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.email is not null
			and sc.id in (
				select v.scholarid
				from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _submission.venue and r.priority = 0
					and v.active and v.accepted = 'accepted'
				union
				select unnest(_submission.admins)
			)
			and sc.id <> new.scholarid
			and not (sc.id = any(_submission.authors))
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission.id and c.scholarid = sc.id
			)
			and public.notification_allowed(sc.id, 'SubmissionEditorConflicted');
	end if;

	-- An admin who records an editor's conflict for them removed them from the submission, and
	-- the editor is told so, as when an admin removes anyone.
	if _caller is not null and _caller <> new.scholarid then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'AssignmentRemoved',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(caller.name), ''), 'A venue admin'),
				coalesce(caller.email, ''),
				coalesce(nullif(btrim(_role_name), ''), 'editor'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		left join public.scholars caller on caller.id = _caller
		where sc.id = new.scholarid and sc.email is not null;
	end if;

	return new;
end;
$$;

alter function public._hand_off_editor_on_conflict () OWNER to "postgres";

revoke
execute on function public._hand_off_editor_on_conflict ()
from
	public,
	anon,
	authenticated;

drop trigger if exists hand_off_editor_on_conflict on public.conflicts;

create trigger hand_off_editor_on_conflict
after insert on public.conflicts for each row
execute function public._hand_off_editor_on_conflict ();

insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('BiddingDigest', true),
	('CallForBids', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('InviteAccepted', true),
	('NewBid', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionsNeedEditors', true),
	('SubmissionsReady', true),
	('ThanksPendingReview', true),
	('ThanksReceived', true),
	('ThanksShared', true),
	('TokensMinted', false),
	('TokensReceived', true),
	('TransactionApproved', true),
	('TransactionsPending', true),
	('UnmatchedNameJoined', true),
	('VenueApproved', true),
	('VenueDeactivated', true),
	('VolunteerPaused', false)
on conflict (key) do update set default_on = excluded.default_on;

insert into public.optional_emails (event, preference) values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('BiddingDigest', 'BiddingDigest'),
	('CallForBids', 'CallForBids'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('NewBid', 'NewBid'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionsNeedEditors'),
	('SubmissionNeedsEditor', 'SubmissionsNeedEditors'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionsPending', 'TransactionsPending'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueApproved', 'VenueApproved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueReactivated', 'VenueDeactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update set preference = excluded.preference;

delete from public.optional_emails where event not in ('AvailabilityReminder', 'BiddingDigest', 'CallForBids', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'InviteDeclined', 'NewBid', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'BiddingDigest', 'CallForBids', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'NewBid', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerPaused');
