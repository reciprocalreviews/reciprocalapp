-- Asking for more time, and what papers need from their editors (#59, #295).

alter table public.roles
add column people_needed integer not null default 1 constraint roles_people_needed_check check (people_needed between 0 and 20);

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

-- request_compensation: a scholar says they finished work on a submission and asks to
-- be paid for it.
--
-- Found by the venue's own manuscript ID, because that is what the venue's reviewing
-- system shows the scholar, and scoped to the venue, because manuscript IDs are only
-- unique within one. SECURITY DEFINER because the scholar may not be able to see the
-- submission at all: a backlog submission imported before its editor joined has nobody
-- on the platform who could have seated them, and reviewers in a role without volunteering
-- see nothing they are not assigned to.
--
-- With an assignment already in place, this only stamps compensation_requested_at.
-- Without one, it files a CLAIM: an unapproved, non-offer assignment stamped the same
-- way, which any approver may approve and pay in one step (complete_assignment) or
-- decline with a reason (decline_offer). Filing one requires being an accepted volunteer
-- in the role -- active or not, since this is past work -- and not an author of the
-- submission. On a paper reviewed here only someone assigned in the role can ask, and anyone
-- else is told there is no such submission, so guessing IDs can't show that one exists.
-- A claim cannot be filed in a priority-0 role: an editor seat carries
-- authority over the submission, and editors are paid by marking it done.
--
-- Returns the submission and who to tell: the scholar seated in the role's approving
-- role on the submission, as a new offer tells (offer_notice_recipients); failing that, its
-- priority-0 editors; failing that, the venue's admins. Each tier leaves out the
-- requester and anyone conflicted before asking whether it is empty, so a conflicted
-- approver hands the request on rather than swallowing it. Unlike an offer, a request is
-- pay owed for finished work, so it falls back rather than reaching nobody. Also returns
-- the submission's title, the role's name and the requester's name, for the email.
-- Computed here because the requester cannot see the other assignments that answer it,
-- and often not the submission either.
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
	where s.venue = _venue and s.externalid = btrim(coalesce(_externalid, ''))
		and (not s.hosted or exists (
			select 1 from public.assignments a
			where a.submission = s.id and a.role = _role and a.scholar = _caller and a.approved
		));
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

-- What the signed-in scholar still has to do, as their profile's Tasks table renders it.
--
-- Two rules in one function, because they are one question: which of my assignments is
-- actually waiting on me?
--
-- 1. Work I have finished is not waiting on me. An assignment with compensation_requested_at
--    set is awaiting an APPROVER, and belongs on their list -- getAssignmentsAwaitingCompensation
--    already puts it there -- rather than on mine. supabase/functions/remind/index.ts draws the
--    same line for the same reason.
--
-- 2. A priority-0 (editor) assignment is seated on EVERY submission at a venue with a sole
--    editor: create_submission and bulk_import_submissions both do it, and the row stays
--    approved-and-uncompleted for the life of the paper, because only mark_submission_done
--    completes it. It is a standing seat, not a piece of work. Listing them all told an editor
--    their entire venue was a personal to-do list, labelled every paper in it a "review" they
--    were not doing, and buried the submissions that genuinely did need them. So an editor row
--    appears only when the submission is actually waiting on the editor:
--      'unstaffed' -- nobody is seated in a non-editor role yet, so review cannot start until
--                     the editor recruits or approves someone.
--      'ready'     -- every seated non-editor assignment is settled. That is exactly the
--                     blocker set mark_submission_done computes, so this list and that button
--                     can never disagree about whether a paper can be closed.
--    Anything between the two -- reviewers seated and working -- is waiting on the reviewers,
--    not on the editor, and drops off.
--    A paper reviewed here is never 'unstaffed': public.papers_needing_attention says what one
--    needs. One that was withdrawn or rejected is 'ready', since all that is left is closing it.
--
-- SECURITY DEFINER is load-bearing here rather than habitual, and for the same reason as
-- submission_has_editor above: whether a submission is waiting on its editor is an aggregate
-- over SIBLING assignment rows, and the assignments SELECT policy admits those to an editor
-- only `and not public.isConflicted(submission)`. Run as the caller, a conflicted editor would
-- see no siblings and every one of their submissions would report 'unstaffed' -- the dangerous
-- direction, since it is the one that puts rows back on the list. It reports only on the
-- caller's OWN assignments, so it discloses nothing they could not already select.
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
			when s.stage in ('withdrawn', 'rejected') then 'ready'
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
			and (not s.hosted or s.stage in ('withdrawn', 'rejected') or exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			))
		)
	order by s.created_at desc, m.assignment;
$$;

-- erasures after a restore.
create or replace function public.forget_scholar (_scholar uuid) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_placeholder text := 'erased-' || _scholar || '@invalid';
	_emails int;
	_copied int;
	_audit int;
	_old_email text;
	-- How many ORCID mirror rows went with them. Always 0 or 1; reported because the
	-- receipt is what an erasure request is answered with.
	_orcid integer := 0;
begin
	if _scholar is null then
		raise exception 'forget_scholar requires a scholar id';
	end if;

	-- Captured BEFORE the scholars row below is scrubbed. Mail where this scholar was
	-- merely copied, or was the person replies went to, is reachable only by address:
	-- emails.cc and emails.reply_to hold addresses, and neither is matched by the
	-- scholar/sender scrub further down.
	select email into _old_email from public.scholars where id = _scholar;

	-- The identity behind the account. The row stays so the foreign keys hold, but
	-- nothing in it points at a person any more, and the credentials are destroyed
	-- so the account cannot be used again.
	update auth.users
	set
		email = _placeholder,
		phone = null,
		encrypted_password = null,
		raw_user_meta_data = '{}'::jsonb,
		raw_app_meta_data = '{}'::jsonb,
		confirmation_token = '',
		recovery_token = '',
		email_change = ''
	where id = _scholar;

	-- ORCID is the login identity; `status` is free text the scholar wrote about
	-- themselves and can name anyone.
	update public.scholars
	set
		name = null,
		email = null,
		orcid = null,
		-- Erasure destroys the identity, so it must destroy the privilege with it. A
		-- tombstone that is still a steward appears on the public /about list as
		-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
		-- last-steward guard on behalf of a uuid nobody can sign into — letting the
		-- last real steward be demoted while nobody is left who can act.
		steward = false,
		-- Emptied rather than nulled: `status` is NOT NULL. It is free text the
		-- scholar wrote about themselves and can name anyone, so it has to go.
		status = '',
		-- The same holds for what they said they can evaluate.
		topics = '',
		methods = '',
		available = false
	where id = _scholar;

	-- What they wrote when offering to review: free text, like the status, about a paper.
	-- The offers themselves stay, as the rest of their assignments do.
	delete from public.offer_expertise e using public.assignments a
	where e.assignment = a.id and a.scholar = _scholar;

	-- Papers they had begun and not submitted. Nobody else has ever seen them.
	delete from public.submission_drafts where creator = _scholar;

	-- Files on submitted papers stay for their other authors, but not who sent them or what they
	-- called them, which is often their name. Nor what they opened.
	update public.submission_files set uploader = null, original_name = '' where uploader = _scholar;
	update public.file_downloads set scholar = null where scholar = _scholar;

	-- Invitations to link this account, or sent to their address. The messages are attributed to
	-- nobody and hold a working link, so the pass over emails below would miss them.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb,
		wording = null
	where event in (
		'AuthorInvited', 'SubmissionWithdrawn', 'AuthorRemoved',
		'ReviewInvitedByEmail', 'ReviewReminderByEmail', 'ReviewInvitationCancelled'
	) and scholar is null and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
		or id in (
			select l.email_id from public.review_invitation_links l
			join public.review_invitations i on i.id = l.invitation
			where i.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

	-- Letters they wrote as an editor are the venue's word to its authors, so they stay, unsigned.
	update public.submission_letters set writer = null where writer = _scholar;
	update public.submission_checks set checker = null where checker = _scholar;

	-- Invitations to review: what they wrote goes, and one still waiting for an answer won't get it.
	-- Not cancelled through _cancel_invitations, which would write to them. Those sent to their
	-- address keep nothing of whom they were to.
	delete from public.review_invitation_links l using public.review_invitations i
	where i.id = l.invitation and (i.scholar = _scholar or i.email = lower(_old_email));
	update public.review_invitations
	set note = '', name = '', email = null, reminder = null, reminder_writer = null,
		status = case when status = 'invited' then 'cancelled' else status end
	where scholar = _scholar or email = lower(_old_email);
	update public.review_invitations set inviter = null where inviter = _scholar;
	update public.review_invitations set reminder_writer = null where reminder_writer = _scholar;
	delete from public.email_authors where scholar = _scholar;

	-- Why they asked for more time.
	update public.extension_requests e set reason = '' from public.assignments a
	where a.id = e.assignment and a.scholar = _scholar;

	-- Requests to change a paper's authors keep the list before and after: their entry in each goes,
	-- and so does the reason they wrote for any of their own.
	update public.author_change_requests r
	set
		previous = public._without_contact(r.previous, _scholar, _old_email),
		people = public._without_contact(r.people, _scholar, _old_email),
		reason = case when r.proposer = _scholar then '' else r.reason end
	where r.proposer = _scholar
		or r.previous <> public._without_contact(r.previous, _scholar, _old_email)
		or r.people <> public._without_contact(r.people, _scholar, _old_email);

	-- Where someone listed them as an author by address, before or without an account. The entry
	-- stays, blank, so that the other authors keep their order.
	if _old_email is not null then
		update public.submission_people
		set name = '', email = null, affiliation = ''
		where lower(email) = lower(_old_email);

		update public.submission_drafts d
		set people = (
			select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb)
			from jsonb_array_elements(d.people) with ordinality as p
			where lower(coalesce(p.value ->> 'email', '')) <> lower(_old_email)
		)
		where position(lower(_old_email) in lower(d.people::text)) > 0;
	end if;

	-- The verification email itself. It is attributed to NOBODY — null scholar, null sender,
	-- so that no branch of the emails SELECT policy matches it and the requester cannot read
	-- the token back out of `args` — which means the redaction pass below, keyed on exactly
	-- those two columns, has never touched it. An erased scholar's unverified candidate
	-- address therefore survived in `email`, and the raw verification URL in `args`,
	-- indefinitely. email_verifications.email_id is what makes it findable (#27).
	--
	-- Runs BEFORE the delete below, because it reads the row being deleted.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where
		id in (
			select email_id from public.email_verifications
			where scholar = _scholar and email_id is not null
		);

	-- A pending verification holds an address that was never even confirmed.
	delete from public.email_verifications where scholar = _scholar;

	-- The ORCID mirror: a cached copy of their name's worth of public record --
	-- affiliation, keywords, recent publications. A hard DELETE rather than a scrub,
	-- and the one table here that gets one, because it is DERIVED: nothing references
	-- it and it can be rebuilt by re-fetching, so there is no reason to keep a husk.
	--
	-- The foreign key is ON DELETE CASCADE and that is NOT enough on its own. Erasure
	-- anonymises the scholar row in place rather than deleting it, so no cascade ever
	-- fires -- the same reason email_verifications is deleted by hand above.
	--
	-- The scholars UPDATE below nulls `orcid`, which is what stops the row coming back:
	-- claim_orcid_refresh skips a scholar with no iD, and the edge function re-reads the
	-- iD before writing, so a batch claimed moments before this runs writes nothing.
	with dropped as (
		delete from public.orcid_profiles where scholar = _scholar returning 1
	) select count(*) into _orcid from dropped;

	-- Queued and sent mail carries the address and, in `args`, rendered values that
	-- can include their name. The row stays as evidence that a message was sent;
	-- its contents do not.
	update public.emails
	set
		email = _placeholder,
		subject = null,
		message = null,
		args = '[]'::jsonb,
		wording = null,
		-- Mail addressed TO this scholar may also have copied others and named a third
		-- party as its reply address. Neither belongs to the erased scholar, but both are
		-- contents of a message whose contents are being destroyed.
		cc = null,
		reply_to = null
	where scholar = _scholar or sender = _scholar;
	get diagnostics _emails = row_count;

	-- Mail about SOMEBODY ELSE that merely copied this scholar, or that replied to them.
	-- The rest of the row belongs to other people and stays; only this scholar's address
	-- leaves it. Without this pass an erased address survived indefinitely in notices about
	-- other scholars — the exact thing erasure exists to prevent.
	if _old_email is not null then
		update public.emails
		set
			cc = nullif(array_remove(cc, _old_email), '{}'::text[]),
			-- One address, or several joined by commas (venue_reply_to): the others stay.
			reply_to = nullif(array_to_string(array(
				select u.address
				from unnest(string_to_array(reply_to, ', ')) with ordinality as u (address, position)
				where lower(u.address) <> lower(_old_email)
				order by u.position
			), ', '), '')
		where (cc is not null and _old_email = any (cc))
			or lower(_old_email) = any (string_to_array(lower(reply_to), ', '));
		get diagnostics _copied = row_count;

		-- A venue may have named their address as one of its own. With none left, its replies go
		-- back to its first admin.
		update public.venues
		set reply_emails = array(
			select u.address
			from unnest(reply_emails) with ordinality as u (address, position)
			where lower(u.address) <> lower(_old_email)
			order by u.position
		)
		where lower(_old_email) = any (string_to_array(lower(array_to_string(reply_emails, ',')), ','));
	else
		_copied := 0;
	end if;

	-- audit_log keeps WHOLE rows, so every edit this scholar's profile ever
	-- received contains their name and address. Scrub the payloads and the actor,
	-- leaving which table changed and when — the append-only guard permits exactly
	-- this much and nothing more.
	perform set_config('app.erasure', 'on', true);

	update public.audit_log
	set
		before = case when before is not null then '{}'::jsonb end,
		after = case when after is not null then '{}'::jsonb end
	where tbl = 'scholars' and row_id = _scholar;
	get diagnostics _audit = row_count;

	update public.audit_log set actor = null where actor = _scholar;

	-- token_events.actor is the only field here that names a person; the ownership
	-- columns are left untouched, because the ledger is reconstructed from them.
	update public.token_events set actor = null where actor = _scholar;

	perform set_config('app.erasure', '', true);

	insert into public.erasures (subject, completed_at)
	values (_scholar, now())
	on conflict (subject) do update set completed_at = now();

	return jsonb_build_object(
		'scholar', _scholar,
		'emails_scrubbed', _emails,
		-- Reported separately from emails_scrubbed: these rows were not scrubbed, only
		-- de-addressed, and the receipt should not imply that mail about other people was
		-- emptied out.
		'emails_uncopied', _copied,
		'audit_payloads_scrubbed', _audit,
		'orcid_profile_deleted', _orcid
	);
end;
$$;

--
-- SECURITY DEFINER so it can read across tables whose policies would otherwise
-- hide a scholar's own assignments from them (venue anonymity rules are about
-- other people seeing them, not about them seeing themselves), with the same
-- self-or-steward check as erasure.
create or replace function public.export_scholar_data (_scholar uuid default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
	_target_email text;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only export your own data' using errcode = 'RR006';
	end if;

	-- Resolved once rather than per row: emails.cc holds addresses, not ids.
	select email into _target_email from public.scholars s where s.id = _target;

	return jsonb_build_object(
		'exported_at', now(),
		'scholar', (select to_jsonb(s) from public.scholars s where s.id = _target),
		'volunteering', (select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb) from public.volunteers v where v.scholarid = _target),
		'submissions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.submissions x where _target = any (x.authors)),
		-- Only their writer may read drafts, so an export a steward runs for someone gets null.
		'submission_drafts', case when _target = _caller then
			(select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) from public.submission_drafts d where d.creator = _target) end,
		'submission_files', (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public.submission_files f
			where f.uploader = _target and (f.draft is null or _target = _caller)),
		'file_downloads', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.file_downloads l
			where l.scholar = _target),
		-- Their own entry on each paper, not their co-authors' addresses.
		'authorship', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.submission_people p
			where p.scholar = _target or lower(p.email) = lower(_target_email)),
		'submission_answers', (select coalesce(jsonb_agg(to_jsonb(w)), '[]'::jsonb)
			from public.submission_answers w join public.submissions x on x.id = w.submission where _target = any (x.authors)),
		-- Not the author lists, which hold their co-authors' addresses.
		'author_change_requests', (select coalesce(jsonb_agg(to_jsonb(q) - 'people' - 'previous' - 'decider'), '[]'::jsonb)
			from public.author_change_requests q where q.proposer = _target),
		'submission_letters', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.submission_letters l where l.writer = _target),
		-- Not who invited them, which the invitation didn't say.
		'review_invitations', (select coalesce(jsonb_agg(to_jsonb(i) - 'inviter' - 'reminder' - 'reminder_writer' - 'reminder_off'), '[]'::jsonb)
			from public.review_invitations i where i.scholar = _target or i.email = lower(_target_email)),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		'extension_requests', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.extension_requests e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		-- What they said they could evaluate when offering, kept apart from the assignment.
		'offer_expertise', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.offer_expertise e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		'conflicts', (select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) from public.conflicts c where c.scholarid = _target),
		'supported_proposals', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.supporters p where p.scholarid = _target),
		'thanks_written', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.thanks t where t.author = _target),
		'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.seq), '[]'::jsonb) from public.transactions t
			where t.creator = _target or t.from_scholar = _target or t.to_scholar = _target),
		'tokens_held', (select coalesce(jsonb_object_agg(currency, n), '{}'::jsonb)
			from (select currency, count(*) as n from public.tokens where scholar = _target group by currency) c),
		-- The ledger makes this possible for the first time: before token_events
		-- there was no record of where a scholar's tokens had been.
		'token_history', (select coalesce(jsonb_agg(to_jsonb(e) order by e.seq), '[]'::jsonb)
			from public.token_events e where e.scholar = _target or e.prev_scholar = _target),
		-- Addressed to them, or copied on it. `m.scholar` names only the To recipient, so
		-- before the cc branch a scholar's own export said nothing about notices they
		-- actually received. SECURITY DEFINER, so this scan is not limited by the emails
		-- SELECT policy — which is what lets it report mail the scholar received but cannot
		-- read the row for. Still only the event and the time: the export says what
		-- arrived, not what it said.
		'emails_received', (select coalesce(jsonb_agg(jsonb_build_object('event', m.event, 'time_sent', m.time_sent)), '[]'::jsonb)
			from public.emails m
			where m.scholar = _target
				or (_target_email is not null and m.cc is not null and _target_email = any (m.cc))),
		-- Which notices they have silenced. Small, but it is a preference they set, and so
		-- part of what the platform holds about them.
		'notification_settings', (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb)
			from public.notification_settings n where n.scholar = _target),
		-- The ORCID mirror. Arguably redundant -- it is a copy of their own public ORCID
		-- record, which they can get from ORCID -- but the promise is everything the
		-- platform holds about them, the platform holds this, and an export that quietly
		-- omitted a section their profile page displays would be a broken promise found
		-- by whoever compared the two.
		'orcid_profile', (select to_jsonb(p) from public.orcid_profiles p where p.scholar = _target)
	);
end;
$$;

-- Seed
insert into public.email_templates (event, template) values
	('AccessibleVersionAdded', 'AccessibleVersionAdded'),
	('AccessibleVersionRequested', 'AccessibleVersionRequested'),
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
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
	('ReviewerConflicted', 'ReviewerConflicted'),
	('ReviewInvitationAccepted', 'ReviewInvitationAccepted'),
	('ReviewInvitationCancelled', 'ReviewInvitationCancelled'),
	('ReviewInvitationDeclined', 'ReviewInvitationDeclined'),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment')
on conflict (event) do update set template = excluded.template;

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'NewFilesAllowed', 'NewFileVersion', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewReminder', 'ReviewReminderByEmail', 'SubmissionWithdrawn', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment');
