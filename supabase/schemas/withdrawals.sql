-- withdraw_submission: any of its authors takes a paper reviewed here out of review (#59, #291).
-- The record stays. Charges nobody has paid are declined, and nobody new is assigned
-- (review_waits_for_payment).
--
-- If nobody but its editor had been assigned, no work was done: what was paid goes back, the
-- editor's seat is released unpaid, and the paper is done. A reserve that cannot cover the refunds
-- leaves them proposed, for an admin to approve, rather than keeping the paper in review.
--
-- Otherwise the venue keeps the tokens to pay the people who did the work, and the paper stays
-- open until its editor closes it out.
--
-- Returns what became of what was paid: 'returned', 'waiting', 'kept' or, when nothing was,
-- 'none'. That tells an author whether anyone had been assigned, and never who or how many.
create or replace function public.withdraw_submission (_submission uuid) returns text language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_path text;
	_work boolean;
	_paid jsonb;
	_total integer;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was withdrawn.';
	_withdrawer text;
begin
	if not public.isAuthor(_submission) then
		raise exception 'Only a paper''s authors can withdraw it' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	if not _s.hosted or _s.stage not in ('submitted', 'returned', 'checked') or _s.status <> 'reviewing' then
		raise exception 'This paper can no longer be withdrawn' using errcode = 'RR058';
	end if;
	select * into _v from public.venues where id = _s.venue;
	_path := coalesce(_v.slug, _v.id::text);
	_withdrawer := coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'A co-author');

	-- An approval in progress finishes first, and counts; a later one is refused. A charge being
	-- paid is likewise either refunded or refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	_work := exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.completed or (a.approved and r.priority > 0))
	);
	select coalesce(jsonb_object_agg(t.from_scholar, public._live_amount(t.currency, t.amount)), '{}'::jsonb),
		coalesce(sum(t.amount), 0)
	into _paid, _total
	from public.transactions t
	where t.id = any (_s.transactions) and t.status = 'approved' and t.amount > 0;

	update public.submissions set stage = 'withdrawn', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	if _work then
		update public.transactions
		set status = 'declined', decliner = _caller, decline_reason = _reason
		where id = any (_s.transactions) and status = 'proposed';
		_tokens := 'kept';
		perform public._tell_handlers(_submission, 'WithdrawalToClose');
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) 'WithdrawnAssignment', sc.id, null::uuid, _v.id, sc.email, null, null,
			jsonb_build_array(_s.title, _v.title, _path, _submission::text)
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.scholars sc on sc.id = a.scholar
		where a.submission = _submission and a.approved and r.priority > 0 and sc.email is not null
			and not public._is_recused(_submission, a.scholar);
	else
		_purpose := 'Refund for withdrawn submission ' || _s.externalid;
		begin
			perform public._refund_authors(_submission, _caller, _purpose, _reason, true, 0);
			_tokens := 'returned';
		exception when sqlstate 'RR003' then
			perform public._refund_authors(_submission, _caller, _purpose, _reason, false, 0);
			_tokens := 'waiting';
			insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
			select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
				jsonb_build_array(_s.externalid, _v.title, _path)
			from public.scholars sc
			where sc.id = any (_v.admins) and sc.email is not null;
		end;
		-- Before the seat goes, so that it is the editor who is told.
		perform public._tell_handlers(_submission, 'WithdrawalClosed');
		delete from public.assignments a
		using public.roles r
		where a.submission = _submission and r.id = a.role and r.priority = 0 and a.approved;
		update public.submissions set status = 'done', completed_at = now() where id = _submission;
	end if;
	if _total = 0 then
		_tokens := 'none';
	end if;

	-- The other authors, with or without accounts, and what became of what each one paid.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'SubmissionWithdrawn', sc.id, null, _v.id, coalesce(sc.email, p.email), null, null,
		jsonb_build_array(
			_s.title, _v.title, _withdrawer, _path,
			case when sc.id is null then '' else _submission::text end,
			case when _tokens = 'returned' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'waiting' then coalesce(_paid ->> sc.id::text, '') else '' end,
			case when _tokens = 'kept' then coalesce(_paid ->> sc.id::text, '') else '' end
		)
	from public.submission_people p
	left join public.scholars sc on sc.id = p.scholar
	where p.submission = _submission
		and p.scholar is distinct from _caller
		and p.disowned_at is null
		and coalesce(sc.email, p.email) is not null;

	return _tokens;
end;
$$;

alter function public.withdraw_submission (uuid) OWNER to "postgres";

revoke
execute on function public.withdraw_submission (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.withdraw_submission (uuid) to authenticated;
