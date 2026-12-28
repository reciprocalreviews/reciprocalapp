--------------------------------------
-- Schema
--
-- Asking someone to review a paper reviewed here (#59, #295). They read its abstract and the
-- venue's policies, then accept, decline or say they have a conflict. Accepting seats them.
--
-- A table of its own rather than an unfinished assignment, because many rules and counts read
-- assignments: an unanswered invitation must not open the paper, lock its files, count toward
-- someone's limit or count as work done.
--
-- Deliberately NOT audited (audit_log.sql) and NOT published to supabase_realtime: who was asked,
-- and who said no, is between the people assigning a paper's reviewers and the person asked.
create type public.review_invitation_status as enum(
	'invited',
	'accepted',
	'declined',
	'conflicted',
	'cancelled'
);

alter type public.review_invitation_status OWNER to "postgres";

create table if not exists public.review_invitations (
	-- Also the address of the page where it is answered, which only the person invited can read
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	role uuid not null references public.roles (id) on delete cascade,
	scholar uuid not null references public.scholars (id) on delete cascade,
	inviter uuid default null references public.scholars (id) on delete set null,
	status public.review_invitation_status not null default 'invited',
	-- Why they declined, or what their conflict is, if they said
	note text not null default '' constraint review_invitations_note_check check (char_length(note)<=1000),
	created_at timestamp with time zone not null default now(),
	-- When an answer is wanted by. It can still be accepted after this, until it is cancelled.
	reply_by timestamp with time zone not null,
	-- When the review would be due
	due_at timestamp with time zone not null,
	answered_at timestamp with time zone default null
);

-- One open invitation per person per paper, whatever the role.
create unique index review_invitations_open_index on public.review_invitations using btree (submission, scholar)
where
	(status='invited');

create index review_invitations_submission_index on public.review_invitations using btree (submission);

create index review_invitations_scholar_index on public.review_invitations using btree (scholar);

create index review_invitations_role_index on public.review_invitations using btree (role);

create index review_invitations_inviter_index on public.review_invitations using btree (inviter);

--------------------------------------
-- Security
alter table public.review_invitations OWNER to postgres;

alter table public.review_invitations ENABLE row LEVEL SECURITY;

-- Read and written only through the functions below.
revoke all on table public.review_invitations
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Telling people
-- Tell whoever asked for a reviewer, if they still assign that role on the paper and have no
-- conflict with it; otherwise whoever handles the paper.
create or replace function public._tell_inviter (
	_submission uuid,
	_role uuid,
	_inviter uuid,
	_event text
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if _inviter is not null and not public._is_recused(_submission, _inviter) and (
		exists (
			select from public.submissions s
			join public.venues v on v.id = s.venue
			where s.id = _submission and _inviter = any (v.admins)
		) or exists (
			select from public.assignments a
			join public.roles held on held.id = a.role
			join public.roles target on target.id = _role
			where a.submission = _submission and a.scholar = _inviter and a.approved
				and (held.priority = 0 or held.id = target.approver)
		)
	) then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select _event, sc.id, null, s.venue, sc.email, null, null,
			jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text)
		from public.scholars sc
		join public.submissions s on s.id = _submission
		join public.venues v on v.id = s.venue
		where sc.id = _inviter and sc.email is not null;
	else
		perform public._tell_handlers(_submission, _event);
	end if;
end;
$$;

alter function public._tell_inviter (uuid, uuid, uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_inviter (uuid, uuid, uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- Cancel these open invitations, and tell the people invited.
create or replace function public._cancel_invitations (_invitations uuid[]) returns void language sql security definer
set
	search_path='' as $$
	with cancelled as (
		update public.review_invitations i
		set status = 'cancelled', answered_at = now()
		where i.id = any (_invitations) and i.status = 'invited'
		returning i.submission, i.role, i.scholar
	)
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewInvitationCancelled', sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(s.title, v.title, r.name)
	from cancelled c
	join public.scholars sc on sc.id = c.scholar
	join public.submissions s on s.id = c.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = c.role
	where sc.email is not null;
$$;

alter function public._cancel_invitations (uuid[]) OWNER to "postgres";

revoke
execute on function public._cancel_invitations (uuid[])
from
	public,
	anon,
	authenticated,
	service_role;

-- A paper that leaves review, however it does, takes its open invitations with it: withdrawn,
-- returned to its authors, rejected or done.
create or replace function public.close_review_invitations () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	perform public._cancel_invitations(array(
		select i.id from public.review_invitations i
		where i.submission = new.id and i.status = 'invited'
	));
	return null;
end;
$$;

alter function public.close_review_invitations () OWNER to "postgres";

revoke
execute on function public.close_review_invitations ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger close_review_invitations
after update of stage,
status on public.submissions for each row when (
	new.hosted
	and (
		new.stage<>'checked'
		or new.status<>'reviewing'
	)
)
execute function public.close_review_invitations ();

--------------------------------------
-- Inviting
-- invite_to_review: ask someone with an account to take a role on a paper. They needn't volunteer
-- for the venue. Whoever may assign the role may ask. The top role is assigned directly instead.
--
-- Someone who can't be asked is refused the same way whether they wrote the paper or have a conflict
-- with it (RR076), because the person asking may not be allowed to know its authors.
create or replace function public.invite_to_review (
	_submission uuid,
	_role uuid,
	_scholar uuid,
	_due_at timestamp with time zone
) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_v public.venues;
	_r public.roles;
	_reply_by timestamp with time zone;
	_id uuid;
begin
	if not public.can_approve_assignment(_submission, _role) then
		raise exception 'You cannot assign this role on this submission' using errcode = '42501';
	end if;
	-- Locked, so that the paper can't leave review meanwhile, nor two people ask the same person.
	select * into _s from public.submissions where id = _submission for update;
	select * into _r from public.roles where id = _role;
	if not _s.hosted or _r.venueid <> _s.venue or _r.priority = 0 then
		raise exception 'Nobody is invited to this role on this submission' using errcode = '42501';
	end if;
	if _s.stage = 'withdrawn' then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif _s.stage = 'rejected' then
		raise exception 'An editor rejected this submission' using errcode = 'RR074';
	elsif _s.status <> 'reviewing' then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	elsif public._awaiting_payment(_submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	elsif public._awaiting_check(_submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	if not exists (select from public.scholars sc where sc.id = _scholar) or public._is_recused(_submission, _scholar) then
		raise exception 'This person cannot be asked to review this submission' using errcode = 'RR076';
	end if;
	if exists (
		select from public.assignments a where a.submission = _submission and a.scholar = _scholar and a.approved
	) or exists (
		select from public.review_invitations i
		where i.submission = _submission and i.scholar = _scholar and i.status = 'invited'
	) then
		raise exception 'This person is already assigned or invited' using errcode = 'RR077';
	end if;
	if _due_at is null or _due_at <= now() or _due_at > now() + interval '366 days' then
		raise exception 'The review has to be due within the next year' using errcode = 'RR078';
	end if;

	select * into _v from public.venues where id = _s.venue;
	_reply_by := now() + make_interval(days => _v.reply_days);
	insert into public.review_invitations (submission, role, scholar, inviter, reply_by, due_at)
	values (_submission, _role, _scholar, (select auth.uid()), _reply_by, _due_at)
	returning id into _id;

	-- Not the abstract, which is on the page.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewInvited', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, _r.name, _id::text,
			to_char(_due_at at time zone 'UTC', 'FMMonth FMDD, YYYY'),
			to_char(_reply_by at time zone 'UTC', 'FMMonth FMDD, YYYY')
		)
	from public.scholars sc
	where sc.id = _scholar and sc.email is not null;
	return _id;
end;
$$;

alter function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone) OWNER to "postgres";

revoke
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone) to authenticated;

-- The invitations to review a paper that whoever assigns those roles needs to see: the latest to
-- each person, unless it was accepted, which makes it an assignment, or cancelled.
create or replace function public.paper_invitations (_submission uuid) returns table (
	id uuid,
	role uuid,
	scholar uuid,
	status public.review_invitation_status,
	note text,
	created_at timestamp with time zone,
	reply_by timestamp with time zone,
	due_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.role, l.scholar, l.status, l.note, l.created_at, l.reply_by, l.due_at
	from (
		select distinct on (i.role, i.scholar) i.*
		from public.review_invitations i
		where i.submission = _submission
		order by i.role, i.scholar, i.created_at desc
	) l
	where l.status in ('invited', 'declined', 'conflicted')
		and public.can_approve_assignment(_submission, l.role)
	order by l.created_at;
$$;

alter function public.paper_invitations (uuid) OWNER to "postgres";

revoke
execute on function public.paper_invitations (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_invitations (uuid) to authenticated;

-- cancel_invitation: take back an unanswered invitation.
create or replace function public.cancel_invitation (_invitation uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot cancel this invitation' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	perform public._cancel_invitations(array[_invitation]);
end;
$$;

alter function public.cancel_invitation (uuid) OWNER to "postgres";

revoke
execute on function public.cancel_invitation (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.cancel_invitation (uuid) to authenticated;

--------------------------------------
-- Answering
-- What an invitation says, for the person invited, and null for anyone else. Once it is no longer
-- open it says only what became of it, and where the paper is if they accepted.
create or replace function public.review_invitation (_invitation uuid) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select case
		when i.status = 'accepted' then jsonb_build_object(
			'state', 'accepted', 'submission', s.id, 'venue_path', coalesce(v.slug, v.id::text)
		)
		when i.status <> 'invited' then jsonb_build_object('state', i.status)
		when public._is_recused(s.id, i.scholar) then jsonb_build_object('state', 'conflicted')
		else jsonb_build_object(
			'state', 'invited',
			'title', s.title,
			'abstract', s.abstract,
			'expertise', s.expertise,
			'venue', v.title,
			'venue_path', coalesce(v.slug, v.id::text),
			'policies', v.reviewing_policies,
			'role', r.name,
			'role_description', r.description,
			'reply_by', i.reply_by,
			'due_at', i.due_at,
			-- Null when the venue pays nobody, or hasn't said what this pays.
			'pay', case when not v.payment_free then (
				select c.amount from public.compensation c
				where c.role = r.id and c.submission_type = s.submission_type
			) end,
			'shares_pay', r.shares_compensation,
			-- Null when this role isn't told who the authors are.
			'authors', case when not r.anonymous_authors then (
				select coalesce(jsonb_agg(coalesce(nullif(sc.name, ''), p.name) order by p.position), '[]'::jsonb)
				from public.submission_people p
				left join public.scholars sc on sc.id = p.scholar
				where p.submission = s.id
			) end
		)
	end
	from public.review_invitations i
	join public.submissions s on s.id = i.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = i.role
	where i.id = _invitation and i.scholar = (select auth.uid());
$$;

alter function public.review_invitation (uuid) OWNER to "postgres";

revoke
execute on function public.review_invitation (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.review_invitation (uuid) to authenticated;

-- The invitations waiting for the caller's answer, soonest wanted first.
create or replace function public.my_review_invitations () returns table (
	id uuid,
	title text,
	venue text,
	role text,
	reply_by timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select i.id, s.title, v.title, r.name, i.reply_by
	from public.review_invitations i
	join public.submissions s on s.id = i.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = i.role
	where i.scholar = (select auth.uid()) and i.status = 'invited'
		and not public._is_recused(s.id, i.scholar)
	order by i.reply_by;
$$;

alter function public.my_review_invitations () OWNER to "postgres";

revoke
execute on function public.my_review_invitations ()
from
	public,
	anon,
	service_role;

grant
execute on function public.my_review_invitations () to authenticated;

-- answer_invitation: accept, decline or say there is a conflict. Accepting says that they have no
-- conflict and will keep the paper confidential, so it also opens its files to them. Returns what
-- the invitation now is, which is `conflicted` for someone who accepts a paper they turn out to have
-- written, and is unchanged when it had already been answered or cancelled.
create or replace function public.answer_invitation (
	_invitation uuid,
	_answer public.review_invitation_status,
	_note text
) returns public.review_invitation_status language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_i public.review_invitations;
	_status public.review_invitation_status := _answer;
	_existing uuid;
begin
	if _answer is null or _answer not in ('accepted', 'declined', 'conflicted') then
		raise exception 'That is not an answer' using errcode = '22023';
	end if;
	-- The paper first, as everything that ends its review locks it first too.
	perform from public.submissions s
	where s.id = (select i.submission from public.review_invitations i where i.id = _invitation and i.scholar = _caller)
	for update;
	select * into _i from public.review_invitations i where i.id = _invitation and i.scholar = _caller for update;
	if not found then
		raise exception 'Invitation not found' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		return _i.status;
	end if;
	if _answer = 'accepted' and public._is_recused(_i.submission, _caller) then
		_status := 'conflicted';
	end if;

	update public.review_invitations
	set status = _status, answered_at = now(),
		note = case when _status = 'accepted' then '' else left(btrim(coalesce(_note, ''), E' \t\n\r'), 1000) end
	where id = _invitation;

	if _status = 'accepted' then
		-- An offer or claim of theirs becomes the assignment, rather than a duplicate beside it.
		select a.id into _existing from public.assignments a
		where a.submission = _i.submission and a.role = _i.role and a.scholar = _caller
		order by a.id limit 1 for update;
		if found then
			update public.assignments set approved = true, confirmed_at = now(), due_at = _i.due_at where id = _existing;
		else
			insert into public.assignments (venue, submission, scholar, role, offer, approved, confirmed_at, due_at)
			select s.venue, s.id, _caller, _i.role, false, true, now(), _i.due_at
			from public.submissions s where s.id = _i.submission;
		end if;
		perform public._tell_inviter(_i.submission, _i.role, _i.inviter, 'ReviewInvitationAccepted');
	else
		if _status = 'conflicted' then
			insert into public.conflicts (submissionid, scholarid, reason)
			select _i.submission, _caller, left(btrim(coalesce(_note, ''), E' \t\n\r'), 1000)
			where not public.isAuthor(_i.submission)
			on conflict do nothing;
		end if;
		perform public._tell_inviter(_i.submission, _i.role, _i.inviter, 'ReviewInvitationDeclined');
	end if;
	return _status;
end;
$$;

alter function public.answer_invitation (uuid, public.review_invitation_status, text) OWNER to "postgres";

revoke
execute on function public.answer_invitation (uuid, public.review_invitation_status, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.answer_invitation (uuid, public.review_invitation_status, text) to authenticated;

--------------------------------------
-- After assigning
-- confirm_assignment: someone whose offer to review was approved says that they have no conflict and
-- will keep the paper confidential, which opens its files to them, or that they do have one, which
-- takes them off it. Someone who accepted an invitation has already said so.
create or replace function public.confirm_assignment (_submission uuid, _conflicted boolean) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_role uuid;
begin
	perform from public.submissions s where s.id = _submission for update;
	select a.role into _role
	from public.assignments a
	join public.submissions s on s.id = a.submission
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.scholar = _caller and a.approved and not a.completed
		and a.confirmed_at is null and r.priority > 0 and s.hosted and s.status = 'reviewing'
		and not public._is_recused(_submission, _caller)
	order by r.priority limit 1;
	if not found then
		raise exception 'There is nothing to confirm' using errcode = 'RR070';
	end if;

	if _conflicted then
		insert into public.conflicts (submissionid, scholarid) values (_submission, _caller) on conflict do nothing;
		delete from public.assignments a
		using public.roles r
		where r.id = a.role and r.priority > 0 and a.submission = _submission and a.scholar = _caller and not a.completed;
		perform public._tell_inviter(_submission, _role, null, 'ReviewerConflicted');
	else
		update public.assignments a set confirmed_at = now()
		where a.submission = _submission and a.scholar = _caller and a.approved and a.confirmed_at is null;
	end if;
end;
$$;

alter function public.confirm_assignment (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.confirm_assignment (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.confirm_assignment (uuid, boolean) to authenticated;

-- remove_from_paper: take someone who hasn't been paid off a paper reviewed here. They can be
-- invited again, but not put back without being asked.
create or replace function public.remove_from_paper (_assignment uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot remove this assignment' using errcode = '42501';
	end if;
	if not _a.approved or _a.completed or not public._invites_reviewers(_a.submission)
		or (select r.priority from public.roles r where r.id = _a.role) = 0 then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	delete from public.assignments where id = _assignment;
	update public.review_invitations set status = 'cancelled'
	where submission = _a.submission and role = _a.role and scholar = _a.scholar and status = 'accepted';
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'RemovedFromPaper', sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(s.title, v.title, r.name)
	from public.scholars sc
	join public.submissions s on s.id = _a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _a.role
	where sc.id = _a.scholar and sc.email is not null and sc.id is distinct from (select auth.uid());
end;
$$;

alter function public.remove_from_paper (uuid) OWNER to "postgres";

revoke
execute on function public.remove_from_paper (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.remove_from_paper (uuid) to authenticated;
