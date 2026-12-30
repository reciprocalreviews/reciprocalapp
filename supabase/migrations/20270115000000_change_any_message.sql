-- Lets an editor change any one email about a paper before it's sent (#328).

-- Replaced by ones that take the emails someone changed.
drop function public.queue_thanks_emails (uuid, text);

drop function public.refund_submissions (uuid, uuid[], text);

drop function public.close_submission (uuid, uuid[], uuid[], text, text);

--
-- queue_thanks_emails: resolve the right recipients for a note and queue its emails to them.
--
-- The caller names the note and the audience, and nothing else. The arguments each template
-- renders -- the note's own text, the decline reason, the venue path, the submission -- are
-- read from the note's row here, and the body is rendered from the registry at send time, so
-- every value is escaped and any URL in it defanged like every other email's. This function
-- used to take a subject and message rendered by the caller, which let an author calling the
-- RPC directly send branded mail with any subject, body and links to a venue's editors (and,
-- where vetting is off, to its reviewers).
--
-- sender is left null so a recipient cannot read the author's id off the email row.
-- Authorization is per audience, and is what stops an author from bypassing vetting to
-- message reviewers directly:
--   'recipients' -> the submission's approved assignees (excluding the author);
--                   allowed only for an approved note, by a venue admin / editor,
--                   or by the author themselves when the venue vetting is off.
--   'vetters'    -> venue admins + priority-0 editors; the author notifies them.
--   'author'     -> the note's author; a venue admin / editor notifies them.
--
-- `_messages` is the email in words written for this once (#328). Only from someone vetting the
-- note, and never its own author, whose words reach reviewers only as the note.
create or replace function public.queue_thanks_emails (
	_thanks_id uuid,
	_audience text,
	_messages jsonb default null
) returns integer language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_t public.thanks;
	_vet boolean;
	_count integer;
	_path text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select * into _t from public.thanks where id = _thanks_id;
	if not found then
		raise exception 'Thank-you note not found';
	end if;
	select vet_thanks, coalesce(slug, id::text) into _vet, _path from public.venues where id = _t.venue;

	if _messages is not null and (
		public.is_recused(_t.submission)
		or not (public.isAdmin(_t.venue) or public.isPriorityZero(_t.venue))
	) then
		raise exception 'You are not authorized to change this email' using errcode = '42501';
	end if;
	perform public._use_messages(
		_messages,
		case _audience
			when 'recipients' then array['ThanksReceived']
			when 'author_shared' then array['ThanksShared']
			when 'author' then array['ThanksDeclined']
			else '{}'
		end,
		_caller
	);

	if _audience = 'recipients' then
		if _t.status <> 'approved' then
			raise exception 'Only an approved note can be delivered';
		end if;
		if not (
			public.isAdmin(_t.venue)
			or public.isPriorityZero(_t.venue)
			or (not _vet and _caller = _t.author)
		) then
			raise exception 'You are not authorized to deliver this note';
		end if;
		insert into public.emails (event, scholar, sender, venue, email, args)
		select 'ThanksReceived', s.id, null, _t.venue, s.email,
			jsonb_build_array(_t.message, _path, _t.submission::text)
		from (
			select distinct a.scholar
			from public.assignments a
			where a.submission = _t.submission and a.approved = true and a.scholar <> _t.author
		) r
		join public.scholars s on s.id = r.scholar
		where s.email is not null and public.notification_allowed(s.id, 'ThanksReceived');

	elsif _audience = 'vetters' then
		if _caller <> _t.author then
			raise exception 'You are not authorized to notify vetters';
		end if;
		insert into public.emails (event, scholar, sender, venue, email, args)
		select 'ThanksPendingReview', s.id, null, _t.venue, s.email,
			jsonb_build_array(_path, _t.submission::text)
		from (
			select unnest(admins) as scholar from public.venues where id = _t.venue
			union
			select v.scholarid
			from public.volunteers v
			join public.roles r on r.id = v.roleid
			where r.venueid = _t.venue and r.priority = 0 and v.accepted = 'accepted'
		) vt
		join public.scholars s on s.id = vt.scholar
		where s.email is not null and s.id <> _caller
			and public.notification_allowed(s.id, 'ThanksPendingReview');

	-- The author's copy of the GOOD outcome. A separate audience rather than a parameter for
	-- the event, because the event being fixed per audience is what keeps this function from
	-- becoming a way to send any template to anyone: the caller picks an audience from a closed
	-- set, and the function decides both who is written to and what it says it is.
	elsif _audience = 'author_shared' then
		if not (public.isAdmin(_t.venue) or public.isPriorityZero(_t.venue)) then
			raise exception 'You are not authorized to notify the author';
		end if;
		insert into public.emails (event, scholar, sender, venue, email, args)
		select 'ThanksShared', s.id, null, _t.venue, s.email,
			jsonb_build_array(_path, _t.submission::text)
		from public.scholars s
		where s.id = _t.author and s.email is not null
			and public.notification_allowed(s.id, 'ThanksShared');

	elsif _audience = 'author' then
		if not (public.isAdmin(_t.venue) or public.isPriorityZero(_t.venue)) then
			raise exception 'You are not authorized to notify the author';
		end if;
		insert into public.emails (event, scholar, sender, venue, email, args)
		select 'ThanksDeclined', s.id, null, _t.venue, s.email,
			jsonb_build_array(coalesce(_t.decline_reason, ''), _path, _t.submission::text)
		from public.scholars s
		where s.id = _t.author and s.email is not null
			and public.notification_allowed(s.id, 'ThanksDeclined');

	else
		raise exception 'Unknown thanks email audience';
	end if;

	get diagnostics _count = row_count;
	perform public._use_messages(null, '{}', null);
	return _count;
end;
$function$;

revoke
execute on function public.queue_thanks_emails (uuid, text, jsonb)
from
	public,
	anon;

grant
execute on function public.queue_thanks_emails (uuid, text, jsonb) to authenticated;

revoke
execute on function public.queue_thanks_emails (uuid, text, jsonb)
from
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

revoke
execute on function public.refund_submissions (uuid, uuid[], text, jsonb)
from
	service_role;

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

revoke
execute on function public.close_submission (uuid, uuid[], uuid[], text, text, jsonb)
from
	service_role;

-- send_venue_email: email people about their part in a paper, in words written for this once (#328).
--
-- For the emails that an editor's action has the app queue after it. public.queue_email takes no
-- message because it doesn't ask who is calling or whom they write to; this asks both, and then
-- queues through it, so that verified addresses, silenced notices and replies work the same.
--
-- About someone's work on the paper, the caller must be able to assign it, and the work must be in
-- the state the email describes. About the paper being done, they must edit it, and write only to
-- its authors.
create or replace function public.send_venue_email (
	_event text,
	_args text[],
	_scholars uuid[],
	_submission uuid,
	_messages jsonb
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_allowed boolean;
	_sent jsonb;
begin
	select * into _s from public.submissions where id = _submission;
	if _event in (
		'AssignmentApproved', 'AssignmentRemoved', 'OfferDeclined', 'ClaimDeclined', 'WorkCompensated'
	) then
		select bool_and(exists (
			select from public.assignments a
			where a.submission = _submission and a.scholar = who
				and case _event
					when 'AssignmentApproved' then a.approved
					when 'AssignmentRemoved' then not a.approved
					when 'WorkCompensated' then a.completed
					else a.declined_at is not null
				end
				and public.can_approve_assignment(_submission, a.role)
		)) into _allowed
		from unnest(_scholars) who;
	elsif _event = 'SubmissionDone' then
		_allowed := _s.status = 'done' and _scholars <@ _s.authors and public._edits_submission(_submission);
	else
		raise exception 'The email % cannot be sent this way', _event using errcode = '22023';
	end if;
	if _allowed is not true then
		raise exception 'You cannot email these people about this submission' using errcode = '42501';
	end if;

	perform public._use_messages(
		_messages, array(select t.template from public.email_templates t where t.event = _event), (select auth.uid())
	);
	_sent := public.queue_email(_event, _args, _scholars, null, _s.venue, null);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.send_venue_email (text, text[], uuid[], uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.send_venue_email (text, text[], uuid[], uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_venue_email (text, text[], uuid[], uuid, jsonb) to authenticated;

-- remind_payer: email whoever was charged by a venue that the charge awaits them, which is all its
-- admins can do about one, since nobody else may approve spending someone's tokens.
create or replace function public.remind_payer (_transaction uuid, _messages jsonb default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_t public.transactions;
	_sent jsonb;
begin
	select * into _t from public.transactions where id = _transaction;
	if _t.to_venue is null or _t.from_scholar is null or not public.isAdmin(_t.to_venue)
		or (_t.submission is not null and public.is_recused(_t.submission)) then
		raise exception 'You cannot send a reminder of this charge' using errcode = '42501';
	end if;
	if _t.status <> 'proposed' then
		raise exception 'This charge has already been answered' using errcode = 'RR086';
	end if;

	perform public._use_messages(_messages, array['SubmissionChargeNudge'], (select auth.uid()));
	_sent := public.queue_email(
		'SubmissionChargeNudge',
		array[
			_t.purpose,
			(select v.title from public.venues v where v.id = _t.to_venue),
			cardinality(_t.tokens)::text,
			_t.from_scholar::text
		],
		array[_t.from_scholar], null, _t.to_venue, null
	);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.remind_payer (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.remind_payer (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.remind_payer (uuid, jsonb) to authenticated;

-- email_reaches: whether an email would reach anyone, so that whoever is about to send it isn't
-- shown one that won't go. People without a verified address get none, nor do those who silenced
-- it. It says only whether, not who or why, and only to those who could send it.
--
-- `_about` is the thank-you note, for those; the charge, for a reminder of one; and otherwise the
-- submission, with `_scholars` the people it would go to.
create or replace function public.email_reaches (
	_event text,
	_about uuid,
	_scholars uuid[] default null
) returns boolean language plpgsql security definer stable
set
	search_path='' as $$
declare
	_allowed boolean;
	_to uuid[] := _scholars;
begin
	if _event in ('ThanksReceived', 'ThanksShared', 'ThanksDeclined') then
		select
			public.isAdmin(t.venue) or public.isPriorityZero(t.venue),
			case when _event = 'ThanksReceived' then array(
				select a.scholar from public.assignments a
				where a.submission = t.submission and a.approved and a.scholar <> t.author
			) else array[t.author] end
		into _allowed, _to
		from public.thanks t where t.id = _about;
	elsif _event = 'SubmissionChargeNudge' then
		select public.isAdmin(t.to_venue), array[t.from_scholar] into _allowed, _to
		from public.transactions t where t.id = _about;
	elsif _event in (
		'AssignmentApproved', 'AssignmentRemoved', 'OfferDeclined', 'ClaimDeclined', 'WorkCompensated',
		'AssignmentClosedUnpaid', 'SubmissionDone', 'SubmissionRefunded'
	) then
		select public._edits_submission(_about) or exists (
			select from public.roles r where r.venueid = s.venue and public.can_approve_assignment(_about, r.id)
		) into _allowed
		from public.submissions s where s.id = _about;
	end if;
	if _allowed is not true then
		raise exception 'You cannot send this email' using errcode = '42501';
	end if;
	return exists (
		select from public.scholars s
		where s.id = any(_to) and s.email is not null and public.notification_allowed(s.id, _event)
	);
end;
$$;

alter function public.email_reaches (text, uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.email_reaches (text, uuid, uuid[])
from
	public,
	anon,
	service_role;

grant
execute on function public.email_reaches (text, uuid, uuid[]) to authenticated;
