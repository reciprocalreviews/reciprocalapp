-- Payments hidden from recused viewers.
--
-- A payment names its recipient. A currency's minters read every transaction in it and a
-- venue's admins every transaction the venue gives, so a minter or admin who wrote a
-- submission could read who was paid for reviewing it.
--
-- * public.transactions.submission records the submission a charge or a payment is about.
--   It is written by create_submission, complete_assignment and _finish_submission, and is
--   not client-settable: the column allowlists on the table omit it.
-- * public.transaction_hidden is true for a payment on a submission the caller is recused
--   from, to someone who is not one of its authors. The minter and venue-admin branches
--   of the SELECT policy exclude those rows. A transaction's own parties are unaffected.
-- * Existing rows are linked where the record allows it; see the end of this file.

alter table public.transactions
add column submission uuid;

alter table only public.transactions
add constraint "transactions_submission_fkey" foreign key (submission) references public.submissions (id) on delete set null;

create index transactions_submission_index on public.transactions using btree (submission)
where
	submission is not null;

create or replace function public.transaction_hidden (_submission uuid, _to_scholar uuid) returns boolean language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return _submission is not null
		and _to_scholar is not null
		and public.is_recused(_submission)
		and not exists (
			select 1 from public.submissions s
			where s.id = _submission and _to_scholar = any (s.authors)
		);
end;
$$;

alter function public.transaction_hidden (uuid, uuid) owner to "postgres";

revoke execute on function public.transaction_hidden (uuid, uuid) from public, anon;

grant execute on function public.transaction_hidden (uuid, uuid) to authenticated;

drop policy "transactions are only visible to minters and those involved" on public.transactions;

create policy "transactions are only visible to minters and those involved" on public.transactions for
select
	to authenticated using (
		(
			-- The transaction's creator
			(
				(
					select
						auth.uid () as uid
				)=creator
			)
			-- Scholars giving can see their transactions
			or (
				(
					select
						auth.uid () as uid
				)=from_scholar
			)
			-- Scholars receiving can see their transactions
			or (
				(
					select
						auth.uid () as uid
				)=to_scholar
			)
			-- Minters can see all transactions, except a payment for work on a
			-- submission they are recused from
			or (
				(
					select
						auth.uid () as uid
				)=any (
					(
						select
							currencies.minters
						from
							currencies
						where
							(currencies.id=transactions.currency)
					)::uuid[]
				)
				and not public.transaction_hidden (submission, to_scholar)
			)
			-- Giving venue admins can see the venue's transactions given, with the
			-- same exception
			or (
				(from_venue is not null)
				and not public.transaction_hidden (submission, to_scholar)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								venues
							where
								(venues.id=transactions.from_venue)
						)::uuid[]
					)
				)
			)
			-- Receiving venues can see the venue's transactions received
			or (
				(to_venue is not null)
				and (
					(
						select
							auth.uid () as uid
					)=any (
						(
							select
								venues.admins
							from
								public.venues
							where
								(venues.id=transactions.to_venue)
						)::uuid[]
					)
				)
			)
		)
	);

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
        tokens, currency, purpose, status, submission
    ) values (
        _txn_id, _caller, null, _assignment.venue, _assignment.scholar, null,
        _token_ids, _venue.currency, _payment_purpose, 'approved', _assignment.submission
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

-- Backfill. A decided transaction may still take a value here: the immutability trigger
-- guards its status, tokens and decline fields, and this changes none of them. The audit
-- log records each row linked.

-- Charges: a submission lists the transactions that paid for it.
update public.transactions t
set submission = s.id
from public.submissions s
where t.id = any (s.transactions) and t.submission is null;

-- Payments: the audit log records a payment's insert and the completion of the assignment
-- it paid for under one database transaction id. A payment is linked when exactly one
-- submission in that database transaction completed an assignment for its recipient.
-- Closing many submissions at once can pay one editor for several in the same database
-- transaction; those are left unlinked rather than guessed, and counted below.
with candidates as (
	select
		ti.row_id as txn,
		(au.after ->> 'submission')::uuid as submission
	from public.audit_log ti
	join public.audit_log au
		on au.xid = ti.xid
		and au.tbl = 'assignments'
		and au.op = 'UPDATE'
		and coalesce((au.after ->> 'completed')::boolean, false)
		and not coalesce((au.before ->> 'completed')::boolean, false)
		and au.after ->> 'scholar' = ti.after ->> 'to_scholar'
	where ti.tbl = 'transactions' and ti.op = 'INSERT'
		and ti.after ->> 'to_scholar' is not null
		and ti.after ->> 'from_venue' is not null
),
single as (
	select txn, min(submission::text)::uuid as submission
	from candidates
	group by txn
	having count(distinct submission) = 1
)
update public.transactions t
set submission = single.submission
from single
join public.submissions s on s.id = single.submission
where t.id = single.txn and t.submission is null;

do $$
declare
	_linked integer;
	_unlinked integer;
begin
	select count(*) filter (where submission is not null), count(*) filter (where submission is null)
	into _linked, _unlinked
	from public.transactions
	where from_venue is not null and to_scholar is not null and status = 'approved';
	raise notice 'transactions.submission backfill: % venue payments linked, % not linked (gifts, welcome grants, and payments the audit log cannot place)', _linked, _unlinked;
end;
$$;
