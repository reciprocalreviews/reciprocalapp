-- When reviews of papers reviewed here are due: asking for more time, changing the date, and which
-- papers are waiting on an editor (#59, #295).
create type public.extension_status as enum('open', 'agreed', 'declined');

alter type public.extension_status OWNER to "postgres";

create table if not exists public.extension_requests (
	id uuid default gen_random_uuid() not null primary key,
	assignment uuid not null references public.assignments (id) on delete cascade,
	-- The date they asked for
	due_at timestamp with time zone not null,
	reason text not null default '' constraint extension_requests_reason_check check (char_length(reason)<=1000),
	status public.extension_status not null default 'open',
	created_at timestamp with time zone not null default now(),
	answered_at timestamp with time zone default null
);

-- One waiting for an answer at a time. Asking again replaces it.
create unique index extension_requests_open_index on public.extension_requests using btree (assignment)
where
	(status='open');

create index extension_requests_assignment_index on public.extension_requests using btree (assignment, created_at);

--------------------------------------
-- Security
alter table public.extension_requests OWNER to postgres;

alter table public.extension_requests ENABLE row LEVEL SECURITY;

-- Read and written only through the functions below.
revoke all on table public.extension_requests
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- _reviewing_seat: whether this is someone's unfinished work on a paper still being reviewed here,
-- which is all that has a due date to change.
create or replace function public._reviewing_seat (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.assignments a
		join public.submissions s on s.id = a.submission
		join public.roles r on r.id = a.role
		where a.id = _assignment and a.approved and not a.completed and r.priority > 0
			and s.hosted and s.status = 'reviewing' and s.stage = 'checked'
	);
$$;

alter function public._reviewing_seat (uuid) OWNER to "postgres";

revoke
execute on function public._reviewing_seat (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- request_extension: someone assigned to a paper asks for more time. Whoever assigned them is told
-- the first time. Asking again before an answer changes what is asked for without telling them again.
create or replace function public.request_extension (
	_assignment uuid,
	_due_at timestamp with time zone,
	_reason text default ''
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or _a.scholar is distinct from (select auth.uid()) or public._is_recused(_a.submission, _a.scholar) then
		raise exception 'Only whoever is assigned can ask for more time' using errcode = '42501';
	end if;
	if not public._reviewing_seat(_assignment) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _due_at is null or _due_at <= now() or _due_at > now() + interval '366 days' then
		raise exception 'The review has to be due within the next year' using errcode = 'RR078';
	end if;
	if _due_at <= _a.due_at then
		raise exception 'That is no later than it is due now' using errcode = 'RR085';
	end if;
	update public.extension_requests
	set due_at = _due_at, reason = btrim(coalesce(_reason, '')), created_at = now()
	where assignment = _assignment and status = 'open';
	if found then
		return;
	end if;
	insert into public.extension_requests (assignment, due_at, reason)
	values (_assignment, _due_at, btrim(coalesce(_reason, '')));
	perform public._tell_inviter(_a.submission, _a.role, (
		select i.inviter from public.review_invitations i
		where i.submission = _a.submission and i.role = _a.role and i.scholar = _a.scholar and i.status = 'accepted'
		order by i.created_at desc limit 1
	), 'ExtensionRequested');
end;
$$;

alter function public.request_extension (uuid, timestamp with time zone, text) OWNER to "postgres";

revoke
execute on function public.request_extension (uuid, timestamp with time zone, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.request_extension (uuid, timestamp with time zone, text) to authenticated;

-- Tell someone when their work on a paper is due, unless they are the one who decided it.
create or replace function public._tell_due_date (_assignment uuid, _event text) returns void language sql security definer
set
	search_path='' as $$
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select _event, sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(
			s.title, v.title, r.name, to_char(a.due_at at time zone 'UTC', 'FMMonth FMDD, YYYY'),
			coalesce(v.slug, v.id::text), s.id::text
		)
	from public.assignments a
	join public.scholars sc on sc.id = a.scholar
	join public.submissions s on s.id = a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = a.role
	where a.id = _assignment and sc.email is not null and sc.id is distinct from (select auth.uid());
$$;

alter function public._tell_due_date (uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_due_date (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- set_due_date: whoever assigns a role changes when someone's work in it is due, whether or not they
-- asked. This is also how a request is agreed to, so any open one is settled by it.
create or replace function public.set_due_date (
	_assignment uuid,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot change when this is due' using errcode = '42501';
	end if;
	if not public._reviewing_seat(_assignment) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _due_at is null or _due_at <= now() or _due_at > now() + interval '366 days' then
		raise exception 'The review has to be due within the next year' using errcode = 'RR078';
	end if;
	perform public._use_messages(_messages, array['DueDateChanged'], (select auth.uid()));
	update public.assignments set due_at = _due_at where id = _assignment;
	update public.extension_requests set status = 'agreed', answered_at = now()
	where assignment = _assignment and status = 'open';
	perform public._tell_due_date(_assignment, 'DueDateChanged');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.set_due_date (uuid, timestamp with time zone, jsonb) OWNER to "postgres";

revoke
execute on function public.set_due_date (uuid, timestamp with time zone, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_due_date (uuid, timestamp with time zone, jsonb) to authenticated;

-- decline_extension: leave the due date as it is.
create or replace function public.decline_extension (_request uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_e public.extension_requests;
	_a public.assignments;
begin
	select * into _e from public.extension_requests where id = _request;
	-- The assignment is locked first, as everything else that settles a request does.
	select * into _a from public.assignments where id = _e.assignment for update;
	if _a.id is null or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot answer this request' using errcode = '42501';
	end if;
	perform public._use_messages(_messages, array['ExtensionDeclined'], (select auth.uid()));
	update public.extension_requests set status = 'declined', answered_at = now()
	where id = _request and status = 'open';
	if not found or not public._reviewing_seat(_a.id) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	perform public._tell_due_date(_a.id, 'ExtensionDeclined');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.decline_extension (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.decline_extension (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.decline_extension (uuid, jsonb) to authenticated;

-- The latest request for more time on each assignment to a paper, unless it was agreed to, which the
-- due date shows. For whoever asked, and whoever can answer.
create or replace function public.paper_extensions (_submission uuid) returns table (
	id uuid,
	assignment uuid,
	due_at timestamp with time zone,
	reason text,
	status public.extension_status,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.assignment, l.due_at, l.reason, l.status, l.created_at
	from (
		select distinct on (e.assignment) e.*, a.role, a.scholar
		from public.extension_requests e
		join public.assignments a on a.id = e.assignment
		where a.submission = _submission and a.approved and not a.completed
		order by e.assignment, e.created_at desc
	) l
	where l.status <> 'agreed' and not public.is_recused(_submission)
		and (l.scholar = (select auth.uid()) or public.can_approve_assignment(_submission, l.role))
	order by l.created_at;
$$;

alter function public.paper_extensions (uuid) OWNER to "postgres";

revoke
execute on function public.paper_extensions (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_extensions (uuid) to authenticated;

--------------------------------------
-- What needs attention
-- papers_needing_attention: what each paper reviewed here is waiting on, for whoever can do something
-- about it, a row for each thing and role:
--
--   check      -- an editor has to check it
--   returned   -- its authors are correcting it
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
		where s.hosted and s.status = 'reviewing' and s.stage in ('submitted', 'returned', 'checked')
			and (s.venue = _venue or (_venue is null and exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			)))
	), handled as (
		select p.*, r.id as role, r.name as role_name, r.people_needed, r.priority
		from papers p
		join public.roles r on r.venueid = p.venue and r.priority > 0
		where p.stage = 'checked'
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
		select h.id, h.title, h.venue, h.created_at, 'more_time', h.role, h.role_name, h.priority, (
			select count(*) from public.extension_requests e
			join public.assignments a on a.id = e.assignment
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed and e.status = 'open'
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'unanswered', h.role, h.role_name, h.priority, (
			select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited' and i.reply_by < now()
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'past_due', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is null and a.due_at < now()
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'too_few', h.role, h.role_name, h.priority, h.people_needed - (
			(select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved)
			+ (select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited')
		)::integer
		from handled h
		-- Nobody can be invited until its authors pay, which the payment column says.
		where not public._awaiting_payment(h.id)
	)
	select n.id, n.title, n.venue, n.need, n.role, n.role_name, n.count
	from needs n
	where n.count > 0
	order by n.created_at, n.id, n.priority,
		array_position(array['check', 'returned', 'more_time', 'unanswered', 'past_due', 'too_few'], n.need);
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
