-- Refund-and-remove for submissions that should not be in RR, and roles whose holders share
-- one compensation (guest editors splitting an editorial duty).

alter table public.roles
add column if not exists shares_compensation boolean not null default false;


-- What an assignment pays: its role's amount for the submission's type, or null when none is
-- configured. Every payout and payout total is sized here (complete_assignment,
-- _finish_submission, close_submission, close_submissions, venue_reserve_health) so they
-- cannot disagree.
--
-- A role that shares compensation divides that amount among its approved holders on the
-- submission, paid or not: each gets amount / n, and amount % n of them get one more, so 5
-- tokens between two holders pay 3 and 2. Tokens do not divide, so who gets a leftover token
-- is a coin toss: holders are ranked by assignment id, a random v4 UUID, so each has an equal
-- chance on any submission and over many it evens out. The id rather than a draw at payment
-- time, so that holders paid separately agree on who got it and the shares always add up to
-- the amount. It is sized at payment time, so a holder paid before a co-holder was seated
-- was paid in full; the submission page warns about that.
create or replace function public._assignment_pay (_assignment uuid) returns integer language plpgsql security definer stable
set
	search_path to '' as $$
declare
	_a public.assignments;
	_shares boolean;
	_amount integer;
	_n integer;
	_rank integer;
begin
	select * into _a from public.assignments where id = _assignment;
	if not found then
		return null;
	end if;

	select c.amount, r.shares_compensation into _amount, _shares
	from public.roles r
	join public.submissions s on s.id = _a.submission
	left join public.compensation c on c.role = r.id and c.submission_type = s.submission_type
	where r.id = _a.role;

	if _amount is null or not coalesce(_shares, false) then
		return _amount;
	end if;

	select count(*)::integer,
		count(*) filter (where h.id <= _a.id)::integer
	into _n, _rank
	from public.assignments h
	where h.submission = _a.submission and h.role = _a.role and (h.approved or h.id = _a.id);

	if _n <= 1 then
		return _amount;
	end if;

	return _amount / _n + case when _rank <= _amount % _n then 1 else 0 end;
end;
$$;

alter function public._assignment_pay (uuid) OWNER to "postgres";

revoke
execute on function public._assignment_pay (uuid)
from
	public,
	anon,
	authenticated;

--------------------------------------
-- RPC (authoritative definition from migration 20260804020000_token_event_attribution)
create or replace function public.complete_assignment (
	_assignment_id uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _assignment public.assignments;
    _role public.roles;
    _venue public.venues;
    _submission public.submissions;
    _amount integer;
    _available integer;
    _token_ids uuid[];
    _txn_id uuid;
    _mint_txn_id uuid;
    _shortfall integer;
    _mint_purpose text;
    _payment_purpose text;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    select * into _assignment from public.assignments where id = _assignment_id;
    if not found then
        raise exception 'Assignment not found';
    end if;
    if _assignment.completed then
        raise exception 'Assignment is already completed';
    end if;
    -- A claim is the one unapproved assignment that may be completed: the scholar has
    -- said the work is done, so approving it and paying for it are one decision, and the
    -- update below records both. That includes a declined claim, which is how an approver
    -- changes their mind -- approving clears the decline (enforce_assignment_updates).
    if not _assignment.approved and _assignment.compensation_requested_at is null then
        raise exception 'Assignment must be approved before it can be completed';
    end if;

    select * into _role from public.roles where id = _assignment.role;
    if not found then
        raise exception 'Role not found';
    end if;

    -- Authorize the caller against the single definition of the rule. The same
    -- three branches are asserted in TypeScript by canApproveAssignment.unit.ts
    -- and in SQL by atomic_crud_rpc.sql, over the same table of cases.
    if not public.can_approve_assignment(_assignment.submission, _assignment.role) then
        raise exception 'You are not authorized to compensate this assignment';
    end if;

    select * into _venue from public.venues where id = _assignment.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    select * into _submission from public.submissions where id = _assignment.submission;
    if not found then
        raise exception 'Submission not found';
    end if;

    _amount := public._assignment_pay(_assignment_id);
    if _amount is null then
        raise exception 'No compensation amount is configured for this role and submission type';
    end if;

    -- Substitute named placeholders in the localized purpose template.
    -- Supported placeholders: {role}, {title}, {amount}, {shortfall}.
    _payment_purpose := replace(
        replace(_payment_purpose_template, '{role}', _role.name),
        '{title}', _submission.title
    );

    -- How many tokens does the venue actually hold in this currency?
    select count(*) into _available from public.tokens
        where venue = _assignment.venue and currency = _venue.currency;

    if _available < _amount then
        _shortfall := _amount - _available;
        _mint_purpose := replace(
            replace(
                replace(
                    replace(_mint_purpose_template, '{amount}', _amount::text),
                    '{role}', _role.name
                ),
                '{title}', _submission.title
            ),
            '{shortfall}', _shortfall::text
        );

        -- Record a proposed mint so the minter has a pre-explained item to
        -- approve in the venue transactions page.
        insert into public.transactions (
            creator, from_scholar, from_venue, to_scholar, to_venue,
            tokens, currency, purpose, status
        ) values (
            _caller, null, null, null, _assignment.venue,
            array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
            _venue.currency, _mint_purpose, 'proposed'
        ) returning id into _mint_txn_id;

        return jsonb_build_object(
            'status', 'insufficient',
            'shortfall', _shortfall,
            'amount', _amount,
            'mint_transaction_id', _mint_txn_id,
            'venue_id', _assignment.venue,
            'venue_title', _venue.title,
            'currency_id', _venue.currency,
            'scholar_id', _assignment.scholar,
            'submission_id', _assignment.submission,
            'role_name', _role.name
        );
    end if;

    -- Attribute the payout to its transaction. Generated up front: the tokens
    -- move before the transaction row exists, and the token_events trigger reads
    -- app.txn at the moment of the write.
    _txn_id := gen_random_uuid();
    perform set_config('app.txn', _txn_id::text, true);

    -- Take the tokens under lock and reassign them to the scholar. The count
    -- above decided whether to propose a mint; this can still come up short if a
    -- concurrent payout holds the rows it counted, which RR003 reports as a
    -- retryable shortfall rather than paying out tokens the venue no longer has.
    _token_ids := public._move_tokens(
        _venue.currency, null, _assignment.venue, _assignment.scholar, null,
        _amount, 'Insufficient tokens to compensate this assignment'
    );

    -- Record the approved transaction.
    insert into public.transactions (
        id, creator, from_scholar, from_venue, to_scholar, to_venue,
        tokens, currency, purpose, status
    ) values (
        _txn_id, _caller, null, _assignment.venue, _assignment.scholar, null,
        _token_ids, _venue.currency, _payment_purpose, 'approved'
    );

    perform set_config('app.txn', '', true);

    -- Mark the assignment completed, approving a claim along the way.
    update public.assignments set approved = true, completed = true where id = _assignment_id;

    return jsonb_build_object(
        'status', 'transferred',
        'transaction_id', _txn_id,
        'amount', _amount,
        'role_name', _role.name,
        'venue_id', _assignment.venue,
        'scholar_id', _assignment.scholar,
        'submission_id', _assignment.submission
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
	_mint_purpose_template text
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

    -- The outstanding assignments: mark_submission_done's blockers.
    select coalesce(array_agg(a.id), '{}') into _outstanding
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.submission = _submission_id
      and a.approved
      and not a.completed
      and r.priority > 0;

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

    -- Everything this close pays: the assignments being paid, then the editors. _pay is a
    -- subset of the outstanding assignments, so every id in it is on this submission.
    select coalesce(sum(public._assignment_pay(a.id)), 0),
        coalesce(bool_or(public._assignment_pay(a.id) is null), false)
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
        _removed := _removed || jsonb_build_object(
            'scholar_id', _assignment.scholar,
            'role_name', _assignment.role_name
        );
    end loop;

    for _assignment in
        select a.id from public.assignments a where a.id = any(_pay_ids) order by a.id
    loop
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
execute on function public.close_submission (uuid, uuid[], uuid[], text, text)
from
	public,
	anon;

grant
execute on function public.close_submission (uuid, uuid[], uuid[], text, text) to authenticated;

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

-- currency_reserves: for each currency venue, what its reserve holds against what it owes.
--
--   owed                 compensation for approved, unfinished, undeclined assignments on
--                        submissions still under review: what the reserve will be asked for
--   paid_out_90d         everything that left the reserve in the last 90 days
--   charged_90d          what scholars paid into it in the last 90 days
--   pending_mints        proposed mints into it awaiting a minter, and their token count
create or replace function public.currency_reserves (_currency uuid) returns table (
	venue uuid,
	title text,
	path text,
	reserve integer,
	owed integer,
	paid_out_90d integer,
	charged_90d integer,
	pending_mints integer,
	pending_mint_tokens integer
) language sql stable security definer
set
	search_path='' as $$
	select
		v.id,
		coalesce(nullif(btrim(v.short_title), ''), v.title),
		coalesce(v.slug, v.id::text),
		(
			select count(*)::integer from public.tokens t
			where t.currency = _currency and t.venue = v.id
		),
		(
			select coalesce(sum(public._assignment_pay(a.id)), 0)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			where a.venue = v.id
				and a.approved
				and not a.completed
				-- Redundant with `approved` (a declined row is never approved, per
				-- assignments_decline_only_offers_check), but states the intent.
				and a.declined_at is null
				and s.status = 'reviewing'
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.from_venue = v.id and t.status = 'approved'
				and t.created_at > now() - interval '90 days'
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.from_scholar is not null
				and t.status = 'approved' and t.created_at > now() - interval '90 days'
		),
		(
			select count(*)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		),
		(
			select coalesce(sum(t.amount), 0)::integer from public.transactions t
			where t.currency = _currency and t.to_venue = v.id and t.status = 'proposed'
				and t.from_scholar is null and t.from_venue is null
		)
	from public.venues v
	where v.id in (select private.currency_venues (_currency))
	order by 2;
$$;


alter function public.currency_reserves (uuid) OWNER to "postgres";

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
--   short     the reserve cannot cover its refunds, so nothing about it changed
--   refunded  returned and gone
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
	_t public.transactions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
	_short boolean;
	_path text;
	_purpose text;
	_txn_id uuid;
	_token_ids uuid[];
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
		else
			-- Can the reserve return every approved charge, in each charge's currency?
			select exists (
				select 1
				from (
					select t.currency, sum(t.amount) as owed
					from public.transactions t
					where t.id = any(_s.transactions) and t.status = 'approved' and t.to_venue = _venue
					group by t.currency
				) o
				where o.owed > (
					select count(*) from public.tokens k where k.venue = _venue and k.currency = o.currency
				)
			) into _short;

			if _short then
				_verdict := 'short';
			else
				_purpose := replace(
					replace(_purpose_template, '{title}', coalesce(nullif(btrim(_s.title), ''), _s.externalid)),
					'{id}', _s.externalid
				);
				-- Who to tell, and how much each got back.
				_refunded := '{}'::jsonb;

				for _t in
					select * from public.transactions t
					where t.id = any(_s.transactions) and t.status <> 'declined' and t.from_scholar is not null
					order by t.created_at
				loop
					if _t.status = 'approved' and _t.to_venue = _venue and _t.amount > 0 then
						_txn_id := gen_random_uuid();
						perform set_config('app.txn', _txn_id::text, true);
						_token_ids := public._move_tokens(
							_t.currency, null, _venue, _t.from_scholar, null,
							_t.amount, 'The venue''s reserve cannot cover this refund'
						);
						insert into public.transactions (
							id, creator, from_scholar, from_venue, to_scholar, to_venue,
							tokens, currency, purpose, status
						) values (
							_txn_id, _caller, null, _venue, _t.from_scholar, null,
							_token_ids, _t.currency, _purpose, 'approved'
						);
						perform set_config('app.txn', '', true);
						_refunded := jsonb_set(
							_refunded, array[_t.from_scholar::text],
							to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0) + _t.amount)
						);
					elsif _t.status = 'proposed' then
						update public.transactions
						set status = 'declined', decliner = _caller,
							decline_reason = 'The submission was withdrawn and its payments returned.'
						where id = _t.id;
						_refunded := jsonb_set(
							_refunded, array[_t.from_scholar::text],
							to_jsonb(coalesce((_refunded ->> _t.from_scholar::text)::integer, 0))
						);
					end if;
				end loop;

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
			end if;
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


alter function public.refund_submissions (uuid, uuid[], text) OWNER to "postgres";

revoke
execute on function public.refund_submissions (uuid, uuid[], text)
from
	public,
	anon;

grant
execute on function public.refund_submissions (uuid, uuid[], text) to authenticated;

-- Re-created above, so re-close EXECUTE to anon (Supabase's default privileges re-grant it).
revoke
execute on function public.complete_assignment (uuid, text, text),
public.currency_reserves (uuid)
from
	public,
	anon;
