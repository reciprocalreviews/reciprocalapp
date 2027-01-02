-- Paying and closing out with a decision about a paper reviewed here, and correcting one (#298).
alter table public.released_decisions
add column reason text default null constraint released_decisions_reason_check check (btrim(reason)<>'' and char_length(reason)<=20000);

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

create or replace function public._review_to_answer (_review uuid, _version integer) returns public.reviews language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews;
begin
	perform from public.submissions s
	where s.id = (select r.submission from public.reviews r where r.id = _review)
	for update;
	select * into _r from public.reviews where id = _review for update;
	if public.can_approve_assignment(_r.submission, _r.role) is not true then
		raise exception 'You cannot answer this review' using errcode = '42501';
	end if;
	if not exists (
		select from public.submissions s
		where s.id = _r.submission and s.hosted and s.status = 'reviewing' and s.stage in ('checked', 'decided', 'withdrawn')
	) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _version is distinct from (select max(v.version) from public.review_versions v where v.review = _review) then
		raise exception 'This review was changed since you read it' using errcode = 'RR093';
	end if;
	return _r;
end;
$$;

create or replace function public._accept_waiting (_assignment uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if public._awaits_answer(_assignment) then
		perform public._decide_review(r.id, 'accepted', '', true) from public.reviews r where r.assignment = _assignment;
	end if;
end;
$$;

alter function public._accept_waiting (uuid) OWNER to "postgres";

revoke
execute on function public._accept_waiting (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.scholar_tasks () returns table (
	assignment uuid,
	submission uuid,
	title text,
	venue uuid,
	role uuid,
	role_name text,
	priority integer,
	state text
) language sql security definer stable
set
	"search_path" to '' as $$
	with mine as (
		select a.id as assignment, a.submission, r.id as role, r.name as role_name, r.priority
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.scholar = (select auth.uid())
			and a.approved
			and not a.completed
			and a.compensation_requested_at is null
	)
	select
		m.assignment,
		s.id,
		s.title,
		s.venue,
		m.role,
		m.role_name,
		m.priority,
		case
			when m.priority > 0 then 'assigned'
			when s.stage in ('withdrawn', 'rejected', 'decided') then 'ready'
			when not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			) then 'unstaffed'
			else 'ready'
		end
	from mine m
	join public.submissions s on s.id = m.submission
	where m.priority > 0
		or (
			s.status = 'reviewing'
			and not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission
					and o.approved
					and not o.completed
					and orr.priority > 0
			)
			-- One reviewed here waits for a decision first, which papers_needing_attention says.
			and not public._undecided(s.id)
		)
	order by s.created_at desc, m.assignment;
$$;

drop function public.my_decision (uuid);

drop function public.decision_preview (uuid);

drop function public.release_decision (uuid, integer, uuid[], jsonb);

drop function public.paper_decisions (uuid);

create or replace function public._may_write_decision (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.submissions s
		cross join (select public._decision_part(_submission) as part) p
		where s.id = _submission and s.hosted and (
			(s.stage = 'checked' and s.status = 'reviewing' and p.part <> 'none')
			or (s.stage = 'decided' and p.part = 'decides'
				and not exists (select from public.submissions n where n.previous = s.id and n.hosted))
		)
	);
$$;

alter function public._may_write_decision (uuid) OWNER to "postgres";

revoke
execute on function public._may_write_decision (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.my_decision (_submission uuid) returns table (
	part public.decision_part,
	decision uuid,
	letter text,
	note text,
	-- 0 before the first save
	revision integer,
	updated_at timestamp with time zone,
	-- Whether they can write now
	open boolean
) language sql security definer stable
set
	search_path='' as $$
	select p.part, d.decision, coalesce(d.letter, ''), coalesce(d.note, ''), coalesce(d.revision, 0), d.updated_at,
		public._may_write_decision(_submission)
	from (select public._decision_part(_submission) as part) p
	left join public.decision_drafts d on d.submission = _submission and d.writer = (select auth.uid())
	where p.part <> 'none';
$$;

alter function public.my_decision (uuid) OWNER to "postgres";

revoke
execute on function public.my_decision (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.my_decision (uuid) to authenticated;

create or replace function public.save_decision (
	_submission uuid,
	_revision integer,
	_decision uuid default null,
	_letter text default '',
	_note text default ''
) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $$
begin
	if public._decision_part(_submission) is not distinct from 'none' or public._decision_part(_submission) is null then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	perform from public.submissions s where s.id = _submission for update;
	if not public._may_write_decision(_submission) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _decision is not null and not exists (
		select from public.venue_decisions d
		join public.submissions s on s.venue = d.venueid
		where d.id = _decision and s.id = _submission and d.outcome <> 'desk_reject'
	) then
		raise exception 'The venue does not offer that decision' using errcode = 'RR100';
	end if;
	if _revision = 0 then
		return query
		insert into public.decision_drafts as d (submission, writer, decision, letter, note)
		values (_submission, (select auth.uid()), _decision, coalesce(_letter, ''), coalesce(_note, ''))
		on conflict (submission, writer) do nothing
		returning d.revision, d.updated_at;
	else
		return query
		update public.decision_drafts d
		set decision = _decision, letter = coalesce(_letter, ''), note = coalesce(_note, ''),
			revision = d.revision + 1, updated_at = now()
		where d.submission = _submission and d.writer = (select auth.uid()) and d.revision = _revision
		returning d.revision, d.updated_at;
	end if;
	if not found then
		raise exception 'This was changed somewhere else' using errcode = 'RR050';
	end if;
end;
$$;

create or replace function public._settled_by_decision (_submission uuid) returns table (assignment uuid, work text) language sql security definer stable
set
	search_path='' as $$
	select a.id, case when public._awaits_answer(a.id) then 'review' else 'recommendation' end
	from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.approved and not a.completed and r.priority > 0
		and public.can_approve_assignment(_submission, r.id)
		and (public._awaits_answer(a.id) or (
			not public._owes_review(a.id) and exists (
				select from public.decision_recommendations x
				where x.submission = _submission and x.writer = a.scholar and x.role = a.role
			)
		));
$$;

alter function public._settled_by_decision (uuid) OWNER to "postgres";

revoke
execute on function public._settled_by_decision (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.decision_preview (_submission uuid) returns table (
	versions uuid[],
	reviews jsonb,
	improving integer,
	-- How many people would be told the outcome
	reviewers integer,
	warnings jsonb,
	-- Everyone's unfinished work that the caller may approve: whose, what it pays, or null if the venue
	-- hasn't said, and whether releasing accepts it as a 'review' or a 'recommendation', or neither
	work jsonb,
	-- What closing the paper out would pay its editors, or null if the caller can't
	editor_pay integer
) language sql security definer stable
set
	search_path='' as $$
	select v.versions, x.reviews,
		(select count(*) from public.reviews r where r.submission = _submission
			and exists (select from public._review_decision(r.id) d where d.outcome = 'returned'))::integer,
		(select count(*) from public._reviewed_paper(_submission))::integer,
		jsonb_build_object(
			'too_few', (
				select coalesce(sum(greatest(r.people_needed - (
					select count(*) from public.review_versions w
					join public.reviews n on n.id = w.review
					where w.id = any (v.versions) and n.role = r.id
				), 0)), 0)
				from public.roles r
				join public.submissions s on s.id = _submission and s.venue = r.venueid
				where r.priority > 0 and public._review_form(_submission, r.id) <> '[]'::jsonb
			),
			'unsubmitted', (select count(*) from public._leaves_on_decision(_submission)),
			'invited', (select count(*) from public.review_invitations i where i.submission = _submission and i.status = 'invited'),
			'messages', (
				select count(*) from public.paper_messages m
				join public.paper_conversations c on c.id = m.conversation
				where c.submission = _submission and m.withdrawn_at is null and m.created_at > now() - interval '3 days'
					and m.writer is distinct from (select auth.uid())
					and public._in_conversation(c.id, (select auth.uid()))
			),
			'unrecommended', (
				select count(distinct a.scholar) from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = _submission and a.approved and r.decision_part = 'recommends'
					and a.scholar is distinct from (select auth.uid()) and not public._is_recused(_submission, a.scholar)
					and not exists (
						select from public.decision_recommendations x where x.submission = _submission and x.writer = a.scholar
					)
			),
			'conflicted', (
				select count(*) from public.review_versions w
				join public.reviews n on n.id = w.review
				where w.id = any (v.versions) and public._is_recused(_submission, n.scholar)
			),
			'nothing', cardinality(v.versions) - jsonb_array_length(x.reviews),
			'author_changes', (
				select count(*) from public.author_change_requests q where q.submission = _submission and q.status = 'proposed'
			)
		), (
			select coalesce(jsonb_agg(jsonb_build_object(
				'assignment', a.id, 'scholar', a.scholar, 'role_name', r.name, 'work', w.work,
				'amount', public._assignment_pay_excluding(a.id, l.leaving)
			) order by r.priority, r.name, a.id), '[]'::jsonb)
			from public.assignments a
			join public.roles r on r.id = a.role
			left join public._settled_by_decision(_submission) w on w.assignment = a.id
			cross join (select array(select x.id from public._leaves_on_decision(_submission) x) as leaving) l
			where a.submission = _submission and a.approved and not a.completed and r.priority > 0
				and a.id <> all (l.leaving) and public.can_approve_assignment(_submission, r.id)
		), (
			select sum(coalesce(public._assignment_pay(a.id), 0)) filter (where not a.completed)::integer
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission and a.approved and r.priority = 0
			having bool_or(a.scholar = (select auth.uid()))
		)
	from (select public._versions_to_release(_submission) as versions) v
	cross join lateral (select public._reviews_for_authors(v.versions) as reviews) x
	where public._decision_part(_submission) = 'decides'
		and exists (select from public.submissions s where s.id = _submission and s.stage = 'checked' and s.status = 'reviewing');
$$;

alter function public.decision_preview (uuid) OWNER to "postgres";

revoke
execute on function public.decision_preview (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.decision_preview (uuid) to authenticated;

create or replace function public._settle_decided (
	_submission uuid,
	_seats uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_v public.venues;
	_total integer;
	_available integer;
	_mint uuid;
	_seat uuid;
	_paid jsonb;
	_payouts jsonb := '[]';
begin
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	if exists (select from unnest(_seats) x where public._assignment_pay(x) is null) then
		return jsonb_build_object('status', 'unpriced');
	end if;
	select coalesce(sum(public._assignment_pay(x)), 0) into _total from unnest(_seats) x;
	select count(*) into _available from public.tokens where venue = _v.id and currency = _v.currency;
	if _available < _total then
		insert into public.transactions (
			creator, from_scholar, from_venue, to_scholar, to_venue, tokens, currency, purpose, status
		) values (
			(select auth.uid()), null, null, null, _v.id,
			array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_total - _available]), _v.currency,
			replace(replace(replace(replace(
				_mint_purpose_template, '{amount}', _total::text), '{role}', 'reviewer'),
				'{title}', _s.title), '{shortfall}', (_total - _available)::text),
			'proposed'
		) returning id into _mint;
		return jsonb_build_object(
			'status', 'insufficient', 'shortfall', _total - _available, 'total_amount', _total,
			'mint_transaction_id', _mint, 'venue_id', _v.id, 'venue_title', _v.title,
			'currency_id', _v.currency, 'submission_id', _submission
		);
	end if;
	foreach _seat in array _seats loop
		perform public._accept_waiting(_seat);
		_paid := public.complete_assignment(_seat, _payment_purpose_template, _mint_purpose_template);
		if _paid ->> 'status' <> 'transferred' then
			raise exception 'Insufficient tokens to compensate this submission' using errcode = 'RR003';
		end if;
		_payouts := _payouts || jsonb_build_object(
			'transaction_id', _paid -> 'transaction_id', 'scholar_id', _paid -> 'scholar_id',
			'role_name', _paid -> 'role_name', 'amount', _paid -> 'amount'
		);
	end loop;
	return jsonb_build_object(
		'status', 'paid', 'total_amount', _total, 'payouts', _payouts,
		'venue_id', _v.id, 'currency_id', _v.currency, 'submission_id', _submission
	);
end;
$$;

alter function public._settle_decided (uuid, uuid[], text, text) OWNER to "postgres";

revoke
execute on function public._settle_decided (uuid, uuid[], text, text)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public._tell_editors_of_decision (_submission uuid, _event text) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if public._edits_submission(_submission) then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) _event, sc.id, null::uuid, v.id, sc.email, null, null,
			jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text)
		from public.submissions s
		join public.venues v on v.id = s.venue
		join public.assignments a on a.submission = s.id and a.approved
		join public.roles r on r.id = a.role and r.priority = 0
		join public.scholars sc on sc.id = a.scholar
		where s.id = _submission and a.scholar <> (select auth.uid())
			and sc.email is not null and not public._is_recused(s.id, a.scholar);
	else
		perform public._tell_handlers(_submission, _event);
	end if;
end;
$$;

alter function public._tell_editors_of_decision (uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_editors_of_decision (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.release_decision (
	_submission uuid,
	_revision integer,
	_versions uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text,
	_close boolean default false,
	_pay uuid[] default '{}',
	_remove uuid[] default '{}',
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_to_send record;
	_choice public.venue_decisions;
	_ready uuid[];
	_about jsonb;
	_id bigint;
	_seats uuid[];
begin
	if public._decision_part(_submission) is distinct from 'decides' then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	-- Submitting a review and answering one both lock the paper first, so neither can change what is
	-- about to be released.
	perform public._paper_at_stage(_submission, array['checked']::public.submission_stage[]);
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	_to_send := public._decision_to_send(_submission, _revision);
	_choice := _to_send.choice;
	if exists (
		select from public.reviews r cross join lateral public._review_decision(r.id) d
		where r.submission = _submission and d.outcome = 'returned'
	) then
		raise exception 'A review is still being improved' using errcode = 'RR102';
	end if;
	_ready := public._versions_to_release(_submission);
	if _ready is distinct from (select coalesce(array_agg(x order by x), '{}') from unnest(_versions) x) then
		raise exception 'The reviews changed since you read them' using errcode = 'RR103';
	end if;
	perform from public.assignments a where a.submission = _submission order by a.id for update;

	insert into public.released_decisions (
		submission, outcome, name, letter, revision_type, revision_cost, due_at, reviewers_see, decider
	)
	select _submission, _choice.outcome, btrim(_choice.name), (_to_send.draft).letter, t.id, t.submission_cost,
		-- The end of the day, in UTC, as every other due date here is.
		(date_trunc('day', now() at time zone 'utc') + make_interval(days => _choice.due_days, hours => 23, mins => 59, secs => 59)) at time zone 'utc',
		_v.reviewers_see, _caller
	from (select) one
	left join public.submission_types t on t.id = _choice.revision_type and _choice.outcome = 'revise'
	returning id into _id;
	insert into public.released_reviews (decision, version) select _id, x from unnest(_ready) x;

	_about := jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text);
	perform public._use_messages(
		case when jsonb_typeof(_messages) = 'object' then _messages - 'AssignmentClosedUnpaid' else _messages end,
		array['DecisionReleased', 'DecisionToReviewer', 'ReviewNotNeeded', 'DecisionToClose'], _caller
	);
	-- Not what was decided, which would otherwise be read in a list of emails.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionReleased', sc.id, null, _v.id, sc.email, null, null, _about
	from public.scholars sc where sc.id = any (_s.authors) and sc.email is not null;
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionToReviewer', sc.id, null, _v.id, sc.email, null, null, _about || to_jsonb(btrim(_choice.name))
	from public._reviewed_paper(_submission) r
	join public.scholars sc on sc.id = r.scholar
	where sc.email is not null and sc.id <> _caller and public.notification_allowed(sc.id, 'DecisionToReviewer');
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'ReviewNotNeeded', sc.id, null::uuid, _v.id, sc.email, null, null,
		jsonb_build_array(_s.title, _v.title, case when _v.payment_free then '' else _v.title end)
	from public._leaves_on_decision(_submission) a
	join public.scholars sc on sc.id = a.scholar
	where sc.email is not null and not public._is_recused(_submission, sc.id);
	-- Whoever closes it out, when someone else decided and isn't closing it now.
	if not _close then
		perform public._tell_editors_of_decision(_submission, 'DecisionToClose');
	end if;
	perform public._use_messages(null, '{}', null);

	delete from public.assignments where id in (select l.id from public._leaves_on_decision(_submission) l);
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';
	delete from public.decision_drafts where submission = _submission;
	-- Last, since everything above asks about a paper still being reviewed.
	update public.submissions set stage = 'decided', offers_closed = true where id = _submission;

	if _close then
		-- Releasing never waits on what a venue has left to set up, and closing would refuse.
		if exists (
			select from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission and a.approved and not a.completed
				and (r.priority = 0 or a.id = any (_pay))
				and public._assignment_pay_excluding(a.id, coalesce(_remove, '{}')) is null
		) then
			return jsonb_build_object('status', 'unpriced');
		end if;
		return public.close_submission(
			_submission, _pay, _remove, _payment_purpose_template, _mint_purpose_template,
			case when _messages ? 'AssignmentClosedUnpaid'
				then jsonb_build_object('AssignmentClosedUnpaid', _messages -> 'AssignmentClosedUnpaid')
				else '{}'::jsonb end
		);
	end if;
	_seats := array(select w.assignment from public._settled_by_decision(_submission) w order by 1);
	if _seats = '{}' then
		return jsonb_build_object('status', 'nothing');
	end if;
	return public._settle_decided(_submission, _seats, _payment_purpose_template, _mint_purpose_template);
end;
$$;

alter function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
) OWNER to "postgres";

revoke
execute on function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
) to authenticated;

create or replace function public.correct_decision (
	_submission uuid,
	_revision integer,
	_previous bigint,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_last public.released_decisions;
	_to_send record;
	_choice public.venue_decisions;
	_about jsonb;
	_id bigint;
begin
	if public._decision_part(_submission) is distinct from 'decides' then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	if _s.stage is distinct from 'decided' or not public._may_write_decision(_submission) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	select * into _v from public.venues where id = _s.venue;
	select * into _last from public.released_decisions d where d.submission = _submission order by d.id desc limit 1;
	if _last.id is distinct from _previous then
		raise exception 'This decision was already corrected' using errcode = 'RR106';
	end if;
	_to_send := public._decision_to_send(_submission, _revision);
	_choice := _to_send.choice;
	if (_to_send.draft).note = '' then
		raise exception 'Say why the decision is corrected' using errcode = 'RR107';
	end if;

	insert into public.released_decisions (
		submission, outcome, name, letter, reason, revision_type, revision_cost, due_at, reviewers_see, decider
	)
	select _submission, _choice.outcome, btrim(_choice.name), (_to_send.draft).letter, (_to_send.draft).note, t.id, t.submission_cost,
		(date_trunc('day', now() at time zone 'utc') + make_interval(days => _choice.due_days, hours => 23, mins => 59, secs => 59)) at time zone 'utc',
		_last.reviewers_see, _caller
	from (select) one
	left join public.submission_types t on t.id = _choice.revision_type and _choice.outcome = 'revise'
	returning id into _id;
	insert into public.released_reviews (decision, version)
	select _id, r.version from public.released_reviews r where r.decision = _last.id;

	_about := jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text);
	perform public._use_messages(
		_messages, array['DecisionCorrected', 'DecisionChanged', 'DecisionCorrectedByOther'], _caller
	);
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionCorrected', sc.id, null, _v.id, sc.email, null, null, _about
	from public.scholars sc where sc.id = any (_s.authors) and sc.email is not null;
	-- Reviewers were told what was decided, so only if that changed.
	if (_last.outcome, _last.name) is distinct from (_choice.outcome, btrim(_choice.name)) then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select 'DecisionChanged', sc.id, null, _v.id, sc.email, null, null, _about || to_jsonb(btrim(_choice.name))
		from public._reviewed_paper(_submission) r
		join public.scholars sc on sc.id = r.scholar
		where sc.email is not null and sc.id <> _caller and public.notification_allowed(sc.id, 'DecisionChanged');
	end if;
	perform public._tell_editors_of_decision(_submission, 'DecisionCorrectedByOther');
	perform public._use_messages(null, '{}', null);

	delete from public.decision_drafts where submission = _submission;
end;
$$;

alter function public.correct_decision (uuid, integer, bigint, jsonb) OWNER to "postgres";

revoke
execute on function public.correct_decision (uuid, integer, bigint, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.correct_decision (uuid, integer, bigint, jsonb) to authenticated;

create or replace function public.paper_decisions (_submission uuid) returns table (
	id bigint,
	outcome public.decision_outcome,
	name text,
	letter text,
	-- Why it corrects the one before it
	reason text,
	revision_type text,
	revision_cost integer,
	due_at timestamp with time zone,
	decider uuid,
	released_at timestamp with time zone,
	reviews jsonb
) language sql security definer stable
set
	search_path='' as $$
	select d.id, d.outcome, d.name,
		case when w.full or w.letter then d.letter end,
		case when w.full or w.letter then d.reason end,
		case when w.full or w.letter then t.name end,
		case when w.full or w.letter then d.revision_cost end,
		case when w.full or w.letter then d.due_at end,
		case when w.editor then d.decider end,
		d.created_at,
		case when w.full then public._reviews_for_authors(array(
			select x.version from public.released_reviews x where x.decision = d.id
		)) end
	from public.released_decisions d
	left join public.submission_types t on t.id = d.revision_type
	cross join (
		select public.isAuthor(_submission) as author,
			public._decision_part(_submission) = 'decides'
				or public._handles_paper(_submission, (select auth.uid()), null) as editor,
			public._decision_part(_submission) = 'recommends' as recommends
	) who
	left join lateral (
		select r.withheld from public._reviewed_paper(_submission) r where r.scholar = (select auth.uid())
	) mine on true
	cross join lateral (
		select who.author or who.editor or (coalesce(who.recommends, false) and mine.withheld is null) as full, who.editor and not who.author as editor,
			coalesce(not mine.withheld and d.reviewers_see <> 'outcome', false) as letter
	) w
	where d.submission = _submission and (w.full or mine.withheld is not null)
	order by d.id desc;
$$;

alter function public.paper_decisions (uuid) OWNER to "postgres";

revoke
execute on function public.paper_decisions (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_decisions (uuid) to authenticated;

create or replace function public.papers_needing_attention (_venue uuid default null) returns table (
	submission uuid,
	title text,
	venue uuid,
	need text,
	role uuid,
	role_name text,
	count integer
) language sql security definer stable
set
	search_path='' as $$
	with papers as (
		select s.id, s.title, s.venue, s.stage, s.created_at
		from public.submissions s
		where s.hosted and s.status = 'reviewing' and s.stage in ('submitted', 'returned', 'checked', 'decided')
			and (s.venue = _venue or (_venue is null and exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			)))
	), handled as (
		select p.*, p.stage = 'checked' as reviewing, r.id as role, r.name as role_name, r.people_needed, r.priority
		from papers p
		join public.roles r on r.venueid = p.venue and r.priority > 0
		where p.stage in ('checked', 'decided')
			and public.can_approve_assignment(p.id, r.id)
			and (_venue is not null or exists (
				select from public.assignments a
				join public.roles held on held.id = a.role
				where a.submission = p.id and a.scholar = (select auth.uid()) and a.approved
					and (held.priority = 0 or held.id = r.approver)
			))
	), needs as (
		select p.id, p.title, p.venue, p.created_at,
			case p.stage when 'submitted' then 'check' else 'returned' end as need,
			null::uuid as role, null::text as role_name, 0 as priority, 1 as count
		from papers p
		where p.stage in ('submitted', 'returned') and public._edits_submission(p.id)
			and (_venue is not null or (p.stage = 'submitted' and exists (
				select from public.assignments a
				join public.roles held on held.id = a.role
				where a.submission = p.id and a.scholar = (select auth.uid()) and a.approved and held.priority = 0
			)))
		union all
		-- Not only of papers under review, and for their authors too: a question can come after a decision.
		select s.id, s.title, s.venue, s.created_at, 'unread', null, null, 0, sum(u.count)::integer
		from public.paper_conversations c
		join public.submissions s on s.id = c.submission and s.hosted
		cross join lateral (select public._unread_messages(c.id, (select auth.uid())) as count) u
		where u.count > 0
			and (s.venue = _venue or (_venue is null and ((select auth.uid()) = any (s.authors) or exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			))))
			and public._in_conversation(c.id, (select auth.uid())) and public._conversation_open(c.id)
		group by s.id
		union all
		select p.id, p.title, p.venue, p.created_at, 'recommended', x.role, x.role_name, 0, count(*)::integer
		from papers p
		join public.decision_recommendations x on x.submission = p.id
		where p.stage = 'checked' and public._decision_part(p.id) = 'decides'
		group by p.id, p.title, p.venue, p.created_at, x.role, x.role_name
		union all
		-- Every review asked for is in, and nobody recommended anything, which is listed above
		select p.id, p.title, p.venue, p.created_at, 'to_decide', null, null, 0, 1
		from papers p
		where p.stage = 'checked' and public._decision_part(p.id) = 'decides'
			and public._versions_to_release(p.id) <> '{}'
			and not exists (select from public.decision_recommendations x where x.submission = p.id)
			and not exists (
				select from public.assignments a
				where a.submission = p.id and a.approved and not a.completed
					and (public._owes_review(a.id) or public._review_outstanding(a.id))
			)
			and not exists (select from public.review_invitations i where i.submission = p.id and i.status = 'invited')
		union all
		select h.id, h.title, h.venue, h.created_at, 'to_answer', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is not null and public._awaits_answer(a.id)
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'more_time', h.role, h.role_name, h.priority, (
			select count(*) from public.extension_requests e
			join public.assignments a on a.id = e.assignment
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed and e.status = 'open'
		)::integer
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'unanswered', h.role, h.role_name, h.priority, (
			select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited' and i.reply_by < now()
		)::integer
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'past_due', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is null and a.due_at < now()
		)::integer
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'too_few', h.role, h.role_name, h.priority, h.people_needed - (
			(select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved)
			+ (select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited')
		)::integer
		from handled h
		-- Nobody can be invited until its authors pay, which the payment column says.
		where h.reviewing and not public._awaiting_payment(h.id)
	)
	select n.id, n.title, n.venue, n.need, n.role, n.role_name, n.count
	from needs n
	where n.count > 0
	order by n.created_at, n.id, n.priority,
		array_position(array['check', 'returned', 'unread', 'recommended', 'to_decide', 'to_answer', 'more_time', 'unanswered', 'past_due', 'too_few'], n.need);
$$;

insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('CallForVolunteers', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('DecisionChanged', true),
	('DecisionToReviewer', true),
	('InviteAccepted', true),
	('MessageAmongEditors', true),
	('MessageAmongReviewers', true),
	('NewOffer', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionIDChanged', true),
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
	('VolunteerDigest', true),
	('VolunteerPaused', false)
on conflict (key) do update set default_on = excluded.default_on;

insert into public.optional_emails (event, preference) values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('CallForVolunteers', 'CallForVolunteers'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('DecisionChanged', 'DecisionToReviewer'),
	('DecisionToReviewer', 'DecisionToReviewer'),
	('DiscussionOpened', 'MessageAmongReviewers'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionsNeedEditors'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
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
	('VolunteerDigest', 'VolunteerDigest'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update set preference = excluded.preference;

delete from public.optional_emails where event not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'DecisionChanged', 'DecisionToReviewer', 'DiscussionOpened', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerDigest', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'DecisionChanged', 'DecisionToReviewer', 'InviteAccepted', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionIDChanged', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerDigest', 'VolunteerPaused');

insert into public.email_templates (event, template) values
	('AccessibleVersionAdded', 'AccessibleVersionAdded'),
	('AccessibleVersionRequested', 'AccessibleVersionRequested'),
	('AssignmentApproved', 'AssignmentApproved'),
	('AssignmentClosedUnpaid', 'AssignmentClosedUnpaid'),
	('AssignmentRemoved', 'AssignmentRemoved'),
	('AuthorChangeApproved', 'AuthorChangeApproved'),
	('AuthorChangeDeclined', 'AuthorChangeDeclined'),
	('AuthorChangeProposed', 'AuthorChangeProposed'),
	('AuthorChangeRequested', 'AuthorChangeRequested'),
	('AuthorDisowned', 'AuthorDisowned'),
	('AuthorInvited', 'AuthorInvited'),
	('AuthorIsAssigned', 'AuthorIsAssigned'),
	('AuthorLinked', 'AuthorLinked'),
	('AuthorListed', 'AuthorListed'),
	('AuthorRemoved', 'AuthorRemoved'),
	('CallForVolunteers', 'CallForVolunteers'),
	('ClaimDeclined', 'ClaimDeclined'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationPending'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('DecisionChanged', 'DecisionChanged'),
	('DecisionCorrected', 'DecisionCorrected'),
	('DecisionCorrectedByOther', 'DecisionCorrectedByOther'),
	('DecisionRecommended', 'DecisionRecommended'),
	('DecisionReleased', 'DecisionReleased'),
	('DecisionToClose', 'DecisionToClose'),
	('DecisionToReviewer', 'DecisionToReviewer'),
	('DiscussionOpened', 'DiscussionOpened'),
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteDeclined'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('MessageFromAuthors', 'MessageFromAuthors'),
	('MessageFromReviewer', 'MessageFromReviewer'),
	('MessageToAuthors', 'MessageToAuthors'),
	('MessageToReviewer', 'MessageToReviewer'),
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('OfferDeclined', 'OfferDeclined'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
	('ReviewDueSoon', 'ReviewDueSoon'),
	('ReviewerConflicted', 'ReviewerConflicted'),
	('ReviewInvitationAccepted', 'ReviewInvitationAccepted'),
	('ReviewInvitationCancelled', 'ReviewInvitationCancelled'),
	('ReviewInvitationDeclined', 'ReviewInvitationDeclined'),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewNotNeeded', 'ReviewNotNeeded'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewOverdue', 'ReviewOverdue'),
	('ReviewOverdueToEditors', 'ReviewOverdueToEditors'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('ReviewReturned', 'ReviewReturned'),
	('ReviewRevised', 'ReviewRevised'),
	('ReviewSubmitted', 'ReviewSubmitted'),
	('ReviewWithheld', 'ReviewWithheld'),
	('RoleDeleted', 'RoleDeleted'),
	('RoleEnrolled', 'RoleEnrolled'),
	('RoleInvite', 'RoleInvite'),
	('RolePriorityChanged', 'RolePriorityChanged'),
	('RoleRemoved', 'RoleRemoved'),
	('SubmissionAssignedEditor', 'SubmissionAssignedEditor'),
	('SubmissionCharged', 'SubmissionCharged'),
	('SubmissionChargeNudge', 'SubmissionChargeNudge'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionEditorConflicted'),
	('SubmissionHandedOff', 'SubmissionHandedOff'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionNeedsEditor'),
	('SubmissionRefunded', 'SubmissionRefunded'),
	('SubmissionsAssigned', 'SubmissionsAssigned'),
	('SubmissionsAssignedEditor', 'SubmissionsAssignedEditor'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('ThanksDeclined', 'ThanksDeclined'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionDeclinedVenue', 'TransactionDeclinedVenue'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueAddressChanged', 'VenueAddressChanged'),
	('VenueAdminAdded', 'VenueAdminAdded'),
	('VenueAdminRemoved', 'VenueAdminRemoved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueOutOfTokens', 'VenueOutOfTokens'),
	('VenueReactivated', 'VenueReactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerResumed'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment'),
	('WorkCompensated', 'WorkCompensated')
on conflict (event) do update set template = excluded.template;

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DecisionChanged', 'DecisionCorrected', 'DecisionCorrectedByOther', 'DecisionRecommended', 'DecisionReleased', 'DecisionToClose', 'DecisionToReviewer', 'DiscussionOpened', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'MessageFromAuthors', 'MessageFromReviewer', 'MessageToAuthors', 'MessageToReviewer', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewNotNeeded', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');
