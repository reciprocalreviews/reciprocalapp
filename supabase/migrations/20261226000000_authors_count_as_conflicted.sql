-- Authors count as conflicted everywhere.
--
-- A scholar who wrote a submission, or declared a conflict of interest on it, takes no
-- part in handling it, whatever else they are at the venue. A declared conflict was
-- checked in some places and authorship in none.
--
-- * public.is_recused is the one definition, and public.can_approve_assignment refuses
--   anyone it is true for, so every policy and function built on that rule inherits it.
-- * The places that did not go through that rule are brought under it: claiming an
--   unedited submission, the venue's top-role view of names waiting to be matched,
--   finishing a submission, and the lists of who is told about an offer, a compensation
--   request or a matched name.
-- * A conflict is readable by the scholar it names and by the people who assign work on
--   that submission, no longer by every signed-in scholar; and an admin cannot record,
--   change or withdraw one on a submission they are recused from.
-- * A venue's admins no longer read the venue's email log.
-- * public.queue_email takes the submission a staff notice is about and drops recused
--   recipients.

create or replace function public._is_recused (_submission uuid, _scholar uuid) returns boolean language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return _scholar is not null and (
		exists (
			select 1 from public.submissions s
			where s.id = _submission and _scholar = any (s.authors)
		)
		or exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission and c.scholarid = _scholar
		)
	);
end;
$$;

alter function public._is_recused (uuid, uuid) owner to "postgres";

revoke execute on function public._is_recused (uuid, uuid) from public, anon, authenticated;

create or replace function public.is_recused (_submission uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select public._is_recused(_submission, (select auth.uid()));
$$;

alter function public.is_recused (uuid) owner to "postgres";

revoke execute on function public.is_recused (uuid) from public, anon;

grant execute on function public.is_recused (uuid) to authenticated;

create or replace function public.can_approve_assignment (_submission uuid, _role uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select not public.is_recused(_submission) and (exists (
		-- A venue admin can approve anything in their venue.
		select 1
		from public.submissions s
		where s.id = _submission and public.isAdmin(s.venue)
	) or exists (
		-- The priority-0 editor OF THIS SUBMISSION can approve any role on it.
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission
		  and a.scholar = (select auth.uid())
		  and a.approved
		  and r.priority = 0
	) or exists (
		-- Whoever holds the role that approves the role in question, on this submission.
		select 1
		from public.assignments a
		join public.roles target on target.id = _role
		where a.submission = _submission
		  and a.scholar = (select auth.uid())
		  and a.approved
		  and target.approver is not null
		  and a.role = target.approver
	));
$$;

create or replace function public.offer_notice_recipients (_submission uuid, _role uuid) returns setof uuid language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return query
	select distinct a.scholar
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission
	  and a.approved
	  and a.role = target.approver
	  and a.scholar <> (select auth.uid())
	  and not public._is_recused(_submission, a.scholar)
	  and exists (
		select 1
		from public.assignments b
		where b.submission = _submission
		  and b.role = _role
		  and b.offer
		  and b.scholar = (select auth.uid())
	  );
end;
$$;

create or replace function public.can_claim_editor_role (_submission uuid, _role uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select exists (
		select 1
		from public.submissions s
		join public.roles r
			on r.id = _role and r.venueid = s.venue and r.priority = 0
		join public.volunteers v
			on v.roleid = r.id
			and v.scholarid = (select auth.uid())
			and v.active
			and v.accepted = 'accepted'
		where s.id = _submission
		  -- Never a submission the caller wrote or has a conflict on.
		  and not public.is_recused(_submission)
		  and not exists (
				select 1
				from public.assignments a
				join public.roles ar on ar.id = a.role
				where a.submission = _submission and ar.priority = 0
			)
	);
$$;

create or replace function public.request_compensation (_venue uuid, _externalid text, _role uuid) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_submission uuid;
	_priority integer;
	_a public.assignments;
	_recipients uuid[];
	_title text;
	_role_name text;
	_requester text;
	_tier text;
	_approver_role text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select s.id into _submission
	from public.submissions s
	where s.venue = _venue and s.externalid = btrim(coalesce(_externalid, ''));
	if _submission is null then
		raise exception 'No submission with that manuscript ID at this venue'
			using errcode = 'RR020';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;
	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	select * into _a
	from public.assignments a
	where a.submission = _submission and a.role = _role and a.scholar = _caller
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		if _a.declined_at is not null then
			raise exception 'This request was declined' using errcode = 'RR022';
		end if;
		update public.assignments
		set compensation_requested_at = coalesce(compensation_requested_at, now())
		where id = _a.id;
	else
		if _priority = 0 then
			raise exception 'Editors are compensated by marking a submission done'
				using errcode = 'RR023';
		end if;

		if not exists (
			select 1
			from public.volunteers v
			where v.roleid = _role
				and v.scholarid = _caller
				and v.accepted = 'accepted'
		) then
			raise exception 'Only volunteers in this role can request compensation for it'
				using errcode = 'RR024';
		end if;

		if exists (
			select 1 from public.submissions s
			where s.id = _submission and _caller = any (s.authors)
		) then
			raise exception 'Authors cannot request compensation for their own submission'
				using errcode = 'RR024';
		end if;

		insert into public.assignments (venue, submission, scholar, role, offer, approved, compensation_requested_at)
		values (_venue, _submission, _caller, _role, false, false, now());
	end if;

	-- The scholar seated in the role's approving role on this submission. Which of the three
	-- tiers answered is returned too, so the email can say whether the request is the
	-- recipient's to handle or only fell to them because nobody closer to it was seated.
	_tier := 'approver';
	select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission and a.approved and a.role = target.approver
		and a.scholar <> _caller
		and not public._is_recused(_submission, a.scholar);

	-- Failing that, the submission's editors.
	if cardinality(_recipients) = 0 then
		_tier := 'editors';
		select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority = 0
			and a.scholar <> _caller
			and not public._is_recused(_submission, a.scholar);
	end if;

	-- Failing that, the venue's admins.
	if cardinality(_recipients) = 0 then
		_tier := 'admins';
		select coalesce(array_agg(distinct x.scholar), array[]::uuid[]) into _recipients
		from (
			select unnest(v.admins) as scholar
			from public.venues v
			where v.id = _venue
		) x
		where x.scholar <> _caller
			and not public._is_recused(_submission, x.scholar);
	end if;

	select s.title into _title from public.submissions s where s.id = _submission;
	select r.name into _role_name from public.roles r where r.id = _role;
	select sc.name into _requester from public.scholars sc where sc.id = _caller;
	select ar.name into _approver_role
	from public.roles r
	join public.roles ar on ar.id = r.approver
	where r.id = _role;

	return jsonb_build_object(
		'submission', _submission,
		'recipients', to_jsonb(_recipients),
		'title', _title,
		'role', _role_name,
		'requester', _requester,
		'tier', _tier,
		'approver_role', _approver_role
	);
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
		) then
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

create or replace function public._notify_unmatched_name_joined (_scholar uuid) returns integer language plpgsql security definer
set
	search_path to '' as $$
declare
	_key text;
	_name text;
	_sent integer := 0;
begin
	select public.person_name_key(s.name), coalesce(nullif(btrim(s.name), ''), 'A scholar')
	into _key, _name
	from public.scholars s
	where s.id = _scholar;

	if _key is null or _key = '' then
		return 0;
	end if;

	with matched as (
		select u.venue, u.submission, u.role, u.name
		from public.unmatched_assignments u
		where public.person_name_key(u.name) = _key
	),
	approvers as (
		select m.venue, m.submission, m.role, m.name, a.admin as recipient
		from matched m
		join public.venues v on v.id = m.venue
		cross join unnest(v.admins) as a (admin)
		union
		select m.venue, m.submission, m.role, m.name, x.scholar
		from matched m
		join public.assignments x on x.submission = m.submission and x.approved
		join public.roles r on r.id = x.role and r.priority = 0
		union
		select m.venue, m.submission, m.role, m.name, x.scholar
		from matched m
		join public.roles t on t.id = m.role
		join public.assignments x on x.submission = m.submission and x.approved and x.role = t.approver
		union
		-- The venue's top-role holders, who see every unmatched row there.
		select m.venue, m.submission, m.role, m.name, x.scholarid
		from matched m
		join public.roles r on r.venueid = m.venue and r.priority = 0
		join public.volunteers x on x.roleid = r.id and x.active and x.accepted = 'accepted'
	),
	summary as (
		select ap.recipient, ap.venue, ap.role, ap.name, count(distinct ap.submission) as n
		from approvers ap
		where ap.recipient <> _scholar
			and not public._is_recused(ap.submission, ap.recipient)
		group by ap.recipient, ap.venue, ap.role, ap.name
	),
	per_venue as (
		select
			s.recipient,
			s.venue,
			string_agg(
				format(
					'%s as %s (%s)',
					s.name,
					coalesce(nullif(btrim(r.name), ''), 'volunteer'),
					case when s.n = 1 then '1 submission' else s.n || ' submissions' end
				),
				'; ' order by r.priority, s.name
			) as lines
		from summary s
		join public.roles r on r.id = s.role
		group by s.recipient, s.venue
	)
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select
		'UnmatchedNameJoined',
		sc.id,
		-- Unattributed: the scholar did not send this, they only set their name, and
		-- attributing it would let them read who the venue's approvers are.
		null,
		p.venue,
		sc.email,
		null,
		null,
		-- Every element non-null, for the reason _notify_new_volunteer gives.
		jsonb_build_array(
			_name,
			coalesce(nullif(btrim(v.title), ''), 'a venue'),
			coalesce(v.slug, v.id::text),
			_scholar::text,
			p.lines
		)
	from per_venue p
	join public.scholars sc on sc.id = p.recipient
	join public.venues v on v.id = p.venue
	where sc.email is not null
		and public.notification_allowed(sc.id, 'UnmatchedNameJoined');

	get diagnostics _sent = row_count;
	return _sent;
end;
$$;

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

    -- An editor seated on a submission they wrote or have a conflict with does not get to
    -- finish it, or to be paid for editing it.
    if public.is_recused(_submission_id) then
        raise exception 'You wrote this submission or have a conflict with it, so another editor must finish it'
            using errcode = '42501';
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

drop policy "approvers can view unmatched assignments" on public.unmatched_assignments;

drop policy "approvers can dismiss unmatched assignments" on public.unmatched_assignments;

create policy "approvers can view unmatched assignments" on public.unmatched_assignments for
select
	to authenticated using (
		(
			public.can_approve_assignment (submission, role)
			or public.isPriorityZero (venue)
		)
		and not public.is_recused (submission)
	);

create policy "approvers can dismiss unmatched assignments" on public.unmatched_assignments for delete to authenticated using (
	(
		public.can_approve_assignment (submission, role)
		or public.isPriorityZero (venue)
	)
	and not public.is_recused (submission)
);

create or replace function public.can_see_conflicts (_submission uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select not public.is_recused(_submission) and exists (
		select 1
		from public.submissions s
		where s.id = _submission
			and (
				public.isAdmin(s.venue)
				or public.isPriorityZero(s.venue)
				-- Whoever is seated on this submission in a role that approves another.
				or exists (
					select 1
					from public.assignments a
					join public.roles approved_role on approved_role.approver = a.role
					where a.submission = _submission
						and a.scholar = (select auth.uid())
						and a.approved
				)
			)
	);
$$;

alter function public.can_see_conflicts (uuid) owner to "postgres";

revoke execute on function public.can_see_conflicts (uuid) from public, anon;

grant execute on function public.can_see_conflicts (uuid) to authenticated;

drop policy "anyone can see conflicts" on public.conflicts;

drop policy "admins and volunteers can create conflicts" on public.conflicts;

drop policy "admins can update conflicts" on public.conflicts;

drop policy "admins can delete conflicts" on public.conflicts;

create policy "scholars see their own conflicts, and assigners a submission's" on public.conflicts for
select
	to authenticated using (
		scholarid=(
			select
				auth.uid ()
		)
		or public.can_see_conflicts (submissionid)
	);

create policy "admins and volunteers can create conflicts" on "public"."conflicts" as permissive for insert to authenticated
with
	check (
		(
			-- An admin records a conflict for anyone, except on a submission the admin
			-- wrote or has a conflict with: that would be choosing their own reviewers by
			-- elimination.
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
				and not public.is_recused (conflicts.submissionid)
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

create policy "admins can update conflicts" on public.conflicts
for update
	to authenticated using (
		public.isAdmin (
			(
				select
					submissions.venue
				from
					public.submissions
				where
					(submissions.id=conflicts.submissionid)
			)
		)
		and not public.is_recused (conflicts.submissionid)
	);

create policy "admins can delete conflicts" on public.conflicts for DELETE to authenticated using (
	(
		(
			public.isAdmin (
				(
					select
						submissions.venue
					from
						public.submissions
					where
						(submissions.id=conflicts.submissionid)
				)
			)
			and not public.is_recused (conflicts.submissionid)
		)
	)
);

drop policy "senders, recipients, and venue admins can see the emails sent" on public.emails;

create policy "senders and recipients can see the emails sent" on public.emails for
select
	to authenticated using (
		(
			(
				(
					select
						auth.uid () as uid
				)=scholar
			)
			or (
				(
					select
						auth.uid () as uid
				)=sender
			)
		)
	);

-- A sixth parameter is a new function to Postgres, so the old one goes first: left in
-- place, a call that names five arguments or fewer would match both.
drop function public.queue_email (text, text[], uuid[], uuid, uuid);

create or replace function public.queue_email (
	_event text,
	_args text[] default '{}',
	_scholars uuid[] default null,
	_proposal uuid default null,
	_venue uuid default null,
	_submission uuid default null
) returns jsonb language plpgsql security definer
set
	"search_path" to 'public',
	'pg_temp' as $$
declare
	_caller uuid := (select auth.uid());
	_recipients jsonb := '[]'::jsonb;
	-- Notices that someone was assigned answer to whoever assigned them, usually an Associate
	-- Editor, not the venue's first admin: when an assignee can't find the manuscript in the
	-- venue's reviewing system yet, the person who can fix it is the one who assigned them.
	-- Resolved from the caller's own verified address, never from an argument, so no address
	-- crosses the API. Null when they have none, and resolve_venue_reply_to then gives the
	-- row the venue's address as before.
	_reply_to text := case
		when _event in ('AssignmentApproved', 'SubmissionsAssigned', 'SubmissionsAssignedEditor')
		then (select s.email from public.scholars s where s.id = _caller)
	end;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _event is null or _event = '' then
		raise exception 'An event is required';
	end if;
	-- VerifyEmail is the one template that renders an ARGUMENT as a clickable link
	-- (templates.ts `urlArgs`), so allowing it here would let a caller send branded mail
	-- containing a link of their choosing. It is queued only by
	-- public.request_email_verification, which builds the URL itself.
	if _event = 'VerifyEmail' then
		raise exception 'VerifyEmail is queued only by request_email_verification';
	end if;

	-- Resolve scholar recipients. Scholars with no verified contact email are skipped:
	-- scholars.email holds only verified addresses, so a null here means "not verified".
	--
	-- Silenced scholars are skipped too. This is the whole of the opt-out mechanism: the
	-- registry used to say each producer was responsible for consulting
	-- public.notification_settings itself, and exactly one of them ever did, which is why the
	-- profile could only ever offer one checkbox. Resolving it here means marking a template
	-- `optional` is genuinely all it takes.
	--
	-- A template with no public.optional_emails row is consequential, matches nothing here,
	-- and always sends -- so a template missing from the seed fails toward delivering mail.
	if _scholars is not null then
		insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
		select _event, s.id, _caller, _venue, s.email, _reply_to, null, null, to_jsonb(_args)
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event)
			and (_submission is null or not public._is_recused(_submission, s.id));

		-- The same predicate, because this is what the caller is told it sent. Reporting the
		-- unfiltered list would have the application announce "emailed 4 people" for a notice
		-- that reached one, and those counts surface to users as feedback banners.
		select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email)), '[]'::jsonb)
		into _recipients
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event)
			and (_submission is null or not public._is_recused(_submission, s.id));
	end if;

	-- Resolve a proposal's editor addresses.
	if _proposal is not null then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select _event, null, _caller, null, e, null, null, to_jsonb(_args)
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';

		select _recipients || coalesce(jsonb_agg(jsonb_build_object('name', e, 'email', e)), '[]'::jsonb)
		into _recipients
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';
	end if;

	return _recipients;
end;
$$;

alter function public.queue_email (text, text[], uuid[], uuid, uuid, uuid) owner to "postgres";

revoke execute on function public.queue_email (text, text[], uuid[], uuid, uuid, uuid) from public, anon, service_role;

grant execute on function public.queue_email (text, text[], uuid[], uuid, uuid, uuid) to authenticated;
