-- Fixes from the pre-release audit of 0.6.8.
--
-- 1. Clients can no longer rewrite a submission's authors, payments or transactions. No
--    client writes them; definer functions do. While they were writable, an editor could
--    put someone else's payment in a submission's transactions and refund it to themselves.
--    refund_submissions also now returns only an author's own payment to this venue.
-- 2. The functions that pay lock the row they pay for, so concurrent calls (a double click,
--    a bulk close racing Mark done) pay once rather than twice.
-- 3. close_submission sizes its reserve check as if the seats it removes were gone
--    (_assignment_pay_excluding), and a bulk refund settles each submission in its own
--    subtransaction, so one that runs short is skipped instead of undoing the batch.
-- 4. Staff who seat themselves through the add-to-role tools are no longer refused for not
--    answering the joining questions; like anyone seated by someone else, they are asked on
--    the venue page.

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


create or replace function public._assignment_pay_excluding (_assignment uuid, _excluded uuid[]) returns integer language plpgsql security definer stable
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
	where h.submission = _a.submission and h.role = _a.role and (h.approved or h.id = _a.id)
		and not (h.id = any(coalesce(_excluded, '{}')));

	if _n <= 1 then
		return _amount;
	end if;

	return _amount / _n + case when _rank <= _amount % _n then 1 else 0 end;
end;
$$;


create or replace function public._assignment_pay (_assignment uuid) returns integer language sql security definer stable
set
	search_path to '' as $$
	select public._assignment_pay_excluding(_assignment, '{}');
$$;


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
						and t.from_scholar = any(_s.authors)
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
				-- Each submission settles in a subtransaction of its own. The check above counts
				-- the reserve's tokens, but _move_tokens skips tokens another payment has locked,
				-- so it can still come up short (RR003); then only this submission is undone and
				-- marked short, and the rest of the batch carries on.
				begin
					-- Who to tell, and how much each got back.
					_refunded := '{}'::jsonb;

					for _t in
						select * from public.transactions t
						-- Only an author's own payment to this venue is returned.
						where t.id = any(_s.transactions) and t.status <> 'declined' and t.from_scholar = any(_s.authors)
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
				exception when sqlstate 'RR003' then
					perform set_config('app.txn', '', true);
					_verdict := 'short';
				end;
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

    -- Locked, so a double click or a close racing a Complete pays once: the second call
    -- waits, then finds it completed.
    select * into _assignment from public.assignments where id = _assignment_id for update;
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


create or replace function public.pay_missed_work (
	_submission uuid,
	_role uuid,
	_scholar uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_s public.submissions;
	_r public.roles;
	_a public.assignments;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	-- Locked, so two calls for the same missed work (a double click) run one after the
	-- other and the second finds the first's paid seat instead of inserting another.
	select * into _s from public.submissions where id = _submission for update;
	if not found then
		raise exception 'Submission not found';
	end if;

	select * into _r from public.roles where id = _role;
	if not found or _r.venueid <> _s.venue then
		raise exception 'That role does not belong to this submission''s venue' using errcode = 'RR033';
	end if;

	if not public.can_approve_assignment(_submission, _role) then
		raise exception 'You cannot approve this role on this submission' using errcode = '42501';
	end if;

	if _s.status <> 'done' then
		raise exception 'This submission is still under review; assign and compensate as usual'
			using errcode = 'RR033';
	end if;

	if _r.priority = 0 then
		raise exception 'Editors are compensated by marking a submission done' using errcode = 'RR023';
	end if;

	if _scholar = any (_s.authors) then
		raise exception 'Authors cannot be paid for work on their own submission' using errcode = 'RR033';
	end if;

	if exists (
		select 1 from public.conflicts c where c.submissionid = _submission and c.scholarid = _scholar
	) then
		raise exception 'This scholar has a conflict with this submission' using errcode = 'RR033';
	end if;

	select * into _a
	from public.assignments
	where submission = _submission and role = _role and scholar = _scholar
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		update public.assignments
		set approved = true, declined_at = null, declined_by = null, decline_reason = null,
			decline_reason_id = null
		where id = _a.id;
	else
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_s.venue, _submission, _scholar, _role, false, true)
		returning * into _a;
	end if;

	return public.complete_assignment(_a.id, _payment_purpose_template, _mint_purpose_template);
end;
$$;


create or replace function public.create_volunteer (
	_scholarid uuid,
	_roleid uuid,
	_accepted boolean,
	_compensate boolean,
	_papers integer,
	_expertise text default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venueid uuid;
	_invited boolean;
	_existing_count integer;
	_volunteer_id uuid;
	_granted integer := 0;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- Look up the role's venue and whether it is invite-only.
	select venueid, invited into _venueid, _invited from public.roles where id = _roleid;
	if _venueid is null then
		raise exception 'Role not found';
	end if;

	-- Whoever staffs the role (see can_staff_role) may add anyone; otherwise a scholar may
	-- only add themselves, and only to a role that is not invite-only.
	if not (public.can_staff_role(_roleid) or (_caller = _scholarid and not _invited)) then
		raise exception 'You are not authorized to volunteer for this role';
	end if;

	-- A scholar joining a role themselves says what they can evaluate in it and how many
	-- assignments they will take at a time. Without both, editors choosing reviewers know
	-- only a name, and the prompts that used to follow joining were left blank by most.
	-- Whoever seats or invites someone else cannot answer for them; those volunteers are
	-- asked on the venue page instead. RR031.
	-- Staff seating themselves through the add-to-role tools pass no answers; like anyone
	-- seated by someone else, they are asked on the venue page.
	if _caller = _scholarid and _accepted and not public.can_staff_role(_roleid)
		and (coalesce(btrim(_expertise), '') = '' or coalesce(_papers, 0) < 1) then
		raise exception 'Say what you can evaluate and how many assignments you will take at a time'
			using errcode = 'RR031';
	end if;

	-- No duplicate volunteering for the same role. RR004 surfaces the specific
	-- "already volunteered" message.
	if exists (select 1 from public.volunteers where scholarid = _scholarid and roleid = _roleid) then
		raise exception 'Already volunteered for this role' using errcode = 'RR004';
	end if;

	-- Welcome tokens are standing policy of one venue, so they are granted once
	-- per scholar per venue: someone who volunteered elsewhere is still a
	-- newcomer here, and this venue's currency is not one they already hold.
	-- Count only their existing volunteer rows at this venue, before inserting
	-- the new one.
	select count(*) into _existing_count
	from public.volunteers v
	join public.roles r on r.id = v.roleid
	where v.scholarid = _scholarid and r.venueid = _venueid;

	-- Create the volunteer record.
	insert into public.volunteers (scholarid, roleid, active, accepted, expertise, papers)
	values (
		_scholarid, _roleid, _accepted,
		case when _accepted then 'accepted'::public.invited else 'invited'::public.invited end,
		coalesce(btrim(_expertise), ''), _papers
	) returning id into _volunteer_id;

	-- First role at this venue and compensation requested? Settle the welcome
	-- grant in the same transaction, so the volunteer can never exist without it.
	if _existing_count = 0 and _compensate then
		_granted := public._welcome_volunteer(_caller, _scholarid, _roleid, 'Welcome tokens for volunteering');
	end if;

	-- Tell the venue's top-priority role holders -- but only when a scholar volunteered for
	-- THEMSELVES for an OPEN role. That is the news: an admin adding someone is not news to
	-- the admins, and an invitation is answered through accept_role_invite, which stays
	-- deliberately silent because the people who would be told are the ones who sent it.
	--
	-- The predicate is the authorization branch above, reused verbatim rather than restated,
	-- so "may this person volunteer here" and "is this worth telling anyone" cannot drift
	-- apart. It deliberately does not also require _accepted: the interface always passes
	-- true on this path (VolunteerStatus.svelte), and a hand-rolled call passing false makes
	-- a self-invitation that accept_role_invite later resolves without a second notice -- a
	-- dead corner worth accepting to keep one predicate instead of two nearly-identical ones.
	--
	-- Best effort, like delivery itself (see send_email): the volunteer record and its
	-- welcome grant are what must not be lost, and no failure to compose a notice may roll
	-- them back.
	begin
		if _caller = _scholarid and not _invited then
			perform public._notify_new_volunteer(_venueid, _roleid, _scholarid);
		elsif _caller <> _scholarid and _accepted then
			-- The other side of that condition, and the case nobody was told about at all.
			--
			-- An administrator can seat somebody directly, with no invitation to accept. The
			-- notice above is deliberately suppressed for it (it is the admin's own action, so
			-- it is not news to the admins), and RoleInvite only fires where there IS an
			-- invitation -- so the person acquiring a venue commitment, and possibly a welcome
			-- grant with it, was the one party who heard nothing.
			--
			-- Consequential: it is a role with obligations, arriving unasked. No preference is
			-- consulted, for the same reason RoleInvite consults none.
			insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
			select
				'RoleEnrolled', s.id, _caller, _venueid, s.email, null, null,
				to_jsonb(array[
					r.name,
					v.title,
					coalesce(v.slug, v.id::text),
					s.id::text
				])
			from public.scholars s, public.roles r, public.venues v
			where s.id = _scholarid
				and r.id = _roleid
				and v.id = _venueid
				and s.email is not null;
		end if;
	exception when others then
		raise warning 'create_volunteer: volunteer % was created but the venue could not be notified: % (%)',
			_volunteer_id, sqlerrm, sqlstate;
	end;

	-- Return the new volunteer id and what the grant actually came to.
	return jsonb_build_object('volunteer_id', _volunteer_id, 'welcome_granted', _granted);
end;
$function$;


-- CREATE OR REPLACE re-grants EXECUTE through Supabase's default privileges.
alter function public._assignment_pay_excluding (uuid, uuid[]) owner to "postgres";
revoke execute on function public._assignment_pay_excluding (uuid, uuid[]), public._assignment_pay (uuid), public._finish_submission (uuid, uuid, text, text) from public, anon, authenticated;
revoke execute on function public.mark_submission_done (uuid, text, text), public.close_submission (uuid, uuid[], uuid[], text, text), public.refund_submissions (uuid, uuid[], text), public.complete_assignment (uuid, text, text), public.pay_missed_work (uuid, uuid, uuid, text, text), public.create_volunteer (uuid, uuid, boolean, boolean, integer, text) from public, anon;
grant execute on function public.mark_submission_done (uuid, text, text), public.close_submission (uuid, uuid[], uuid[], text, text), public.refund_submissions (uuid, uuid[], text), public.complete_assignment (uuid, text, text), public.pay_missed_work (uuid, uuid, uuid, text, text), public.create_volunteer (uuid, uuid, boolean, boolean, integer, text) to authenticated;
