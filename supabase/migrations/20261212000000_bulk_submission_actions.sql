-- Bulk actions on a venue's submissions: close out (paying editors or no one), open or
-- close bidding, and delete, for a venue's admins and top-role holders.
--
-- mark_submission_done's payout-and-flip tail moves into public._finish_submission so the
-- bulk close pays editors through the same code; mark_submission_done keeps its checks and
-- calls it. Re-creating mark_submission_done re-grants anon EXECUTE (Supabase default
-- privileges), so its revoke travels here too.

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
    select * into _submission from public.submissions where id = _submission_id;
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
            'amount', c.amount
        ) order by a.id
    ) into _editor_assignments
    from public.assignments a
    join public.roles r on r.id = a.role
    left join public.compensation c
        on c.role = a.role and c.submission_type = _submission.submission_type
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
                tokens, currency, purpose, status
            ) values (
                _txn_id, _caller, null, _submission.venue, _editor.scholar_id, null,
                _token_ids, _venue.currency, _payment_purpose, 'approved'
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

    select * into _submission from public.submissions where id = _submission_id;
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

-- close_submissions: close many submissions out at once.
--
-- Every approved, uncompleted non-editor seat is removed unpaid, as the per-submission
-- close-out does for a seat its editor says was not done. With _pay_editors, the editor
-- seats are then paid exactly as mark_submission_done pays them (public._finish_submission);
-- without it, they are removed too and nobody is paid -- for papers decided elsewhere, or
-- that never belonged here. Unapproved bids and claims are left alone: a claim can still be
-- approved after a submission is done.
--
-- The reserve is checked once for the whole batch, so a shortfall proposes one mint, closes
-- nothing, and returns 'insufficient'. _mint_purpose_template takes {amount}, {count} and
-- {shortfall}.
--
-- Own verdicts:
--   done      already done
--   unpriced  paying editors, and an editor seat has no compensation configured
--   closed    closed; the row also carries `payouts` and `removed`, so the caller can tell
--             each person, as close_submission's caller does
create or replace function public.close_submissions (
	_venue uuid,
	_submissions uuid[],
	_pay_editors boolean,
	_payment_purpose_template text,
	_mint_purpose_template text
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
		elsif _pay_editors and exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			left join public.compensation c
				on c.role = a.role and c.submission_type = _s.submission_type
			where a.submission = _s.id and a.approved and not a.completed and r.priority = 0
				and c.amount is null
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
		select coalesce(sum(c.amount), 0) into _total
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.submissions s on s.id = a.submission
		join public.compensation c on c.role = a.role and c.submission_type = s.submission_type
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

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', (select externalid from public.submissions where id = _id),
			'verdict', 'closed',
			'payouts', coalesce(_done->'payouts', '[]'::jsonb),
			'removed', _removed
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

alter function public.close_submissions (uuid, uuid[], boolean, text, text) OWNER to "postgres";

revoke
execute on function public.close_submissions (uuid, uuid[], boolean, text, text)
from
	public,
	anon;

grant
execute on function public.close_submissions (uuid, uuid[], boolean, text, text) to authenticated;

-- set_submissions_open_for_bidding: open or close bidding on many submissions under review.
-- The per-submission set_submission_open_for_bidding admits whoever may answer bids on
-- each; this admits the venue's admins and top-role holders for any of them.
--
-- Own verdicts:
--   done      no longer under review, so bidding is moot
--   updated   bidding is now as asked
create or replace function public.set_submissions_open_for_bidding (
	_venue uuid,
	_submissions uuid[],
	_open boolean
) returns jsonb language plpgsql security definer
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
		else
			update public.submissions set bidding_closed = not _open where id = _id;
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

alter function public.set_submissions_open_for_bidding (uuid, uuid[], boolean) OWNER to "postgres";

revoke
execute on function public.set_submissions_open_for_bidding (uuid, uuid[], boolean)
from
	public,
	anon;

grant
execute on function public.set_submissions_open_for_bidding (uuid, uuid[], boolean) to authenticated;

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
