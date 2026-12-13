-- Pay someone whose work was missed on a done submission, in one step: record an approved
-- assignment and pay it through complete_assignment.

-- Pay someone whose work was missed when the submission was closed. Submissions get marked
-- done before a reviewer was added and paid, and paying them afterwards used to mean the
-- review-time path: assign (emailing "you have been assigned"), confirm the scholar agreed,
-- then complete. This records the work and pays for it in one step, and only on a done
-- submission, so during review the normal flow stays the only one.
--
-- An existing unpaid row for the same scholar and role is approved and paid rather than
-- duplicated. Payment is complete_assignment itself, so the reserve check, the proposed mint
-- when the reserve is short, and the payout are the one code path; on a shortfall the row is
-- left approved and unpaid, payable later with Complete, as for any shortfall.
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

	select * into _s from public.submissions where id = _submission;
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

alter function public.pay_missed_work (uuid, uuid, uuid, text, text) OWNER to "postgres";

revoke
execute on function public.pay_missed_work (uuid, uuid, uuid, text, text)
from
	public,
	anon;

grant
execute on function public.pay_missed_work (uuid, uuid, uuid, text, text) to authenticated;
