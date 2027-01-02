-- Which papers reviewed here are waiting on an editor (#59, #295).
-- papers_needing_attention: what each paper reviewed here is waiting on, for whoever can do something
-- about it, a row for each thing and role:
--
--   check      -- an editor has to check it
--   recommended -- someone recommended a decision, and the caller can make it
--   to_decide  -- every review asked for is in, and the caller can decide
--   returned   -- its authors are correcting it
--   unread     -- a conversation the caller is in has messages they haven't read (paper_messages.sql)
--   to_answer  -- a submitted review hasn't been accepted, sent back or withheld
--   more_time  -- someone asked for more time
--   unanswered -- an invitation wasn't answered by its date
--   past_due   -- a review wasn't finished by its date
--   too_few    -- fewer people have the role, or have been asked and may still say yes, than it needs
--
-- Given a venue, this is every paper the caller could act on there. Without one it is only papers
-- they hold a seat on, at any venue, and not those waiting for authors, because it fills their list
-- of tasks and an admin's would otherwise be their whole venue.
--
-- Someone with a conflict sees nothing about the paper: both rules it asks refuse them.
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

alter function public.papers_needing_attention (uuid) OWNER to "postgres";

revoke
execute on function public.papers_needing_attention (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.papers_needing_attention (uuid) to authenticated;
