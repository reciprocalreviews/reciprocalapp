-- Inviting people to review a paper reviewed here (#59, #295).

alter table public.assignments
add column confirmed_at timestamp with time zone default null,
add column due_at timestamp with time zone default null;

alter table public.roles
add column due_days integer not null default 28,
add constraint "roles_due_days_check" check (due_days between 1 and 365);

alter table public.venues
add column reply_days integer default 7 not null constraint venues_reply_days_check check (reply_days between 1 and 60),
add column reviewing_policies text default '' not null constraint venues_reviewing_policies_check check (char_length(reviewing_policies)<=20000);

grant
update (reply_days, reviewing_policies) on table public.venues to authenticated;

-- Whether people are asked to review this paper rather than assigned to it: it is reviewed here, and
-- still in review.
create or replace function public._invites_reviewers (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.status = 'reviewing'
	);
$$;

alter function public._invites_reviewers (uuid) OWNER to "postgres";

revoke
execute on function public._invites_reviewers (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Nobody is put on such a paper below its top role without agreeing to it: they accept an
-- invitation (review_invitations.sql), or offer and are approved. An offer or claim is made only by
-- the person it is about, or approving one someone else wrote would get around this. A trigger
-- rather than a check in each function, for the same reason as above. It doesn't bind the
-- database's own jobs, which act for nobody.
create or replace function public.reviewers_agree () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if _caller is null
		or not public._invites_reviewers(new.submission)
		or (select r.priority from public.roles r where r.id = new.role) = 0
		or (tg_op = 'INSERT' and not new.approved and new.scholar = _caller)
		or (tg_op = 'UPDATE' and old.offer)
		or (new.approved and new.scholar = _caller and exists (
			select from public.review_invitations i
			where i.submission = new.submission and i.role = new.role and i.scholar = _caller
				and i.status = 'accepted'
		)) then
		return new;
	end if;
	raise exception 'People are invited to review this submission, not assigned' using errcode = 'RR075';
end;
$$;

alter function public.reviewers_agree () OWNER to "postgres";

revoke
execute on function public.reviewers_agree ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger reviewers_agree_on_insert
before insert on public.assignments for each row
execute function public.reviewers_agree ();

create trigger reviewers_agree_on_approval
before update of approved on public.assignments for each row when (
	new.approved
	and not old.approved
)
execute function public.reviewers_agree ();

-- approved_at is this trigger's alone: whatever a client sends for it is replaced.
create or replace function public.stamp_assignment_approval () returns trigger language plpgsql security invoker
set
	search_path='' as $$
begin
	if not new.approved then
		new.approved_at := null;
	elsif tg_op = 'UPDATE' and old.approved then
		new.approved_at := old.approved_at;
	else
		new.approved_at := now();
	end if;
	-- What someone agreed to lasts as long as the assignment, and only they can say it: no client
	-- writes these two.
	if not new.approved then
		new.confirmed_at := null;
		new.due_at := null;
	elsif current_user = 'authenticated' then
		new.confirmed_at := case when tg_op = 'UPDATE' then old.confirmed_at end;
		new.due_at := case when tg_op = 'UPDATE' then old.due_at end;
	end if;
	return new;
end;
$$;

-- A volunteer whose offer to review a paper here is approved has as long as the role usually
-- gives; an invitation names its own date. Named to run after stamp_assignment_approval.
create or replace function public.stamp_due_date () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if new.due_at is null and public._invites_reviewers(new.submission) then
		new.due_at := (
			select now() + make_interval(days => r.due_days)
			from public.roles r
			where r.id = new.role and r.priority > 0
		);
	end if;
	return new;
end;
$$;

alter function public.stamp_due_date () OWNER to "postgres";

revoke
execute on function public.stamp_due_date ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger stamp_due_date
before insert or update of approved on public.assignments for each row when (new.approved)
execute function public.stamp_due_date ();

-- When the caller was assigned to a paper, or null if they aren't or are recused from it.
create or replace function public._assigned_since (_submission uuid) returns timestamp with time zone language sql security definer stable
set
	search_path='' as $$
	select min(coalesce(a.approved_at, a.created_at))
	from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved
		-- The top role is assigned without being asked.
		and (a.confirmed_at is not null or r.priority = 0)
		and not public.is_recused(_submission);
$$;

-- Authors read every answer they gave. An editor does too, and anyone assigned reads the ones
-- meant for them, unless they are recused.
create or replace function public.can_read_answer (
	_submission uuid,
	_audience public.submission_question_audience
) returns boolean language sql security definer stable
set
	search_path='' as $$
	select public.isAuthor(_submission)
		or public._edits_submission(_submission)
		or (
			_audience = 'assigned'
			-- Once they have said they have no conflict and will keep it confidential
			and exists (
				select from public.assignments a
				where a.submission = _submission and a.scholar = (select auth.uid())
					and a.approved and a.confirmed_at is not null
			)
			and not public.is_recused(_submission)
		);
$$;

-- match_assignments: match a name from an import to a scholar, and assign them on every
-- unmatched assignment held under that name and role at the venue that the caller may
-- approve.
--
-- The scholar must already be an accepted, active volunteer in the role, the same rule
-- bulk_import_submissions holds named people to: matching is not a way to hand out a
-- role. A row is skipped, and kept, when the scholar is an author of or conflicted on
-- the submission, or when someone else already holds the role -- or, for a priority-0
-- role, any priority-0 assignment -- on it. If the scholar already has an assignment
-- there, typically a compensation claim filed before anyone could match them, it is
-- approved rather than duplicated.
--
-- Returns the submissions matched, so the client can send the scholar one digest, and
-- how many rows were skipped.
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
		)
		or (_priority <> 0 and public._invites_reviewers(_row.submission)) then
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

--------------------------------------
-- assign_submissions: seat people on submissions the venue already has, from a list.
--
-- The bulk importer can name the person to seat on each manuscript, but only on rows it
-- creates: a manuscript the venue already has is skipped. Submissions authors paid for
-- here are exactly those, so an editor who has just made twenty-five assignments in the
-- venue's reviewing system had to make all twenty-five again by hand. This takes the same
-- list -- manuscript ID and who -- and seats each in one role.
--
-- Each row is {externalid, person} or {externalid, name}: a person the form resolved
-- against the role's volunteers, or a name that matched nobody, kept as an unmatched
-- assignment exactly as an import keeps one. Every row comes back with a verdict.
--
-- With _dry_run nothing is written, and the verdicts are the preview the form shows. That
-- is why the checks live here rather than in the form: conflicts and authorship on another
-- scholar's behalf are not all readable to the caller, and a preview the write then
-- disagreed with would be worse than none. Without it, rows whose verdict is not `ready` or
-- `keep` are SKIPPED rather than refused, so a list that went stale between preview and
-- confirm -- somebody else seated one of these papers meanwhile -- costs those rows and
-- nothing else, the same reason bulk import skips manuscripts it already has.
--
-- Verdicts:
--   missing         no submission at this venue has that manuscript ID
--   duplicate       an earlier row in the list names the same manuscript
--   done            the submission is no longer under review
--   recused         the caller wrote it or is conflicted on it
--   not_volunteer   the person is not an accepted, active volunteer in the role
--   author          the person wrote it
--   conflicted      the person declared a conflict on it
--   already         the person already holds this seat; nothing to do
--   held            someone else holds this role on it (or, for a priority-0 role, any
--                   priority-0 seat); `holder` names them
--   waiting         an imported name in this role is waiting to be matched on it
--   ready / seated  the person can be / was seated
--   keep / kept     the name can be / was kept as an unmatched assignment
create or replace function public.assign_submissions (
	_venue uuid,
	_role uuid,
	_rows jsonb,
	_dry_run boolean
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_priority integer;
	_row jsonb;
	_externalid text;
	_person uuid;
	_name text;
	_submission public.submissions;
	_holder uuid;
	_existing uuid;
	_verdict text;
	_seen text[] := array[]::text[];
	_results jsonb := '[]'::jsonb;
	_seated_by jsonb := '{}'::jsonb;
	_seated integer := 0;
	_kept integer := 0;
	_skipped integer := 0;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The same people who may bulk import: they are the ones managing a backlog.
	if not (public.isAdmin(_venue) or public.isPriorityZero(_venue)) then
		raise exception 'Only venue admins and editors can assign from a list'
			using errcode = '42501';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;

	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	if jsonb_typeof(_rows) is distinct from 'array' or jsonb_array_length(_rows) = 0 then
		raise exception 'No rows provided';
	end if;

	for _row in select * from jsonb_array_elements(_rows)
	loop
		_externalid := btrim(coalesce(_row->>'externalid', ''));
		_person := nullif(_row->>'person', '')::uuid;
		_name := nullif(btrim(coalesce(_row->>'name', '')), '');
		_holder := null;
		_verdict := null;

		if (_person is null) = (_name is null) then
			raise exception 'A row names either a scholar or an unmatched name';
		end if;

		-- Locked, so two people working the same list cannot both seat one paper.
		select s.* into _submission
		from public.submissions s
		where s.venue = _venue and s.externalid = _externalid
		for update;

		if not found then
			_verdict := 'missing';
		elsif _externalid = any(_seen) then
			_verdict := 'duplicate';
		elsif _submission.status <> 'reviewing' then
			_verdict := 'done';
		elsif _caller = any(_submission.authors) or public.isConflicted(_submission.id) then
			_verdict := 'recused';
		elsif _person is not null and not exists (
			select 1 from public.volunteers v
			where v.roleid = _role and v.scholarid = _person and v.active and v.accepted = 'accepted'
		) then
			_verdict := 'not_volunteer';
		elsif _person = any(_submission.authors) then
			_verdict := 'author';
		elsif _person is not null and exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission.id and c.scholarid = _person
		) then
			_verdict := 'conflicted';
		elsif _person is not null and exists (
			select 1 from public.assignments a
			where a.submission = _submission.id and a.role = _role and a.scholar = _person
				and a.approved
		) then
			_verdict := 'already';
		else
			-- One seat per role, and one priority-0 seat per submission, since marking a
			-- submission done pays every approved priority-0 assignment on it.
			select a.scholar into _holder
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission.id
				and a.approved
				and a.scholar is distinct from _person
				and (a.role = _role or (_priority = 0 and r.priority = 0))
			order by a.id
			limit 1;

			if _holder is not null then
				_verdict := 'held';
			elsif exists (
				select 1 from public.unmatched_assignments u
				where u.submission = _submission.id and u.role = _role
			) then
				_verdict := 'waiting';
			elsif _person is not null and _priority <> 0 and public._awaiting_payment(_submission.id) then
				_verdict := 'unpaid';
			elsif _person is not null and _priority <> 0 and public._awaiting_check(_submission.id) then
				_verdict := 'unchecked';
			elsif _priority <> 0 and public._invites_reviewers(_submission.id) then
				_verdict := 'invite';
			elsif _person is not null then
				_verdict := 'ready';
			else
				_verdict := 'keep';
			end if;
		end if;

		if _verdict <> 'missing' then
			_seen := _seen || _externalid;
		end if;

		if not _dry_run then
			if _verdict = 'ready' then
				-- An offer or claim by the same person becomes their approved assignment
				-- rather than a duplicate beside it, as match_assignments does.
				select a.id into _existing
				from public.assignments a
				where a.submission = _submission.id and a.role = _role and a.scholar = _person
				order by a.id
				limit 1;

				if _existing is not null then
					update public.assignments set approved = true where id = _existing;
				else
					insert into public.assignments (venue, submission, scholar, role, offer, approved)
					values (_venue, _submission.id, _person, _role, false, true);
				end if;

				_seated_by := jsonb_set(
					_seated_by,
					array[_person::text],
					to_jsonb(coalesce((_seated_by->>_person::text)::integer, 0) + 1)
				);
				_seated := _seated + 1;
				_verdict := 'seated';
			elsif _verdict = 'keep' then
				insert into public.unmatched_assignments (venue, submission, role, name)
				values (_venue, _submission.id, _role, _name);
				_kept := _kept + 1;
				_verdict := 'kept';
			else
				_skipped := _skipped + 1;
			end if;
		end if;

		_results := _results || jsonb_build_object(
			'externalid', _externalid,
			'submission', case when _verdict = 'missing' then null else _submission.id end,
			'title', case when _verdict = 'missing' then null else _submission.title end,
			'verdict', _verdict,
			'holder', _holder
		);
	end loop;

	return jsonb_build_object(
		'rows', _results,
		'seated', _seated,
		'seated_by', _seated_by,
		'kept', _kept,
		'skipped', _skipped
	);
end;
$$;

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
		args = '[]'::jsonb
	where event in ('AuthorInvited', 'SubmissionWithdrawn', 'AuthorRemoved') and scholar is null and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

	-- Letters they wrote as an editor are the venue's word to its authors, so they stay, unsigned.
	update public.submission_letters set writer = null where writer = _scholar;
	update public.submission_checks set checker = null where checker = _scholar;

	-- Invitations to review: what they wrote goes, and one still waiting for an answer won't get it.
	-- Not cancelled through _cancel_invitations, which would write to them.
	update public.review_invitations
	set note = '', status = case when status = 'invited' then 'cancelled' else status end
	where scholar = _scholar;
	update public.review_invitations set inviter = null where inviter = _scholar;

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
		'review_invitations', (select coalesce(jsonb_agg(to_jsonb(i) - 'inviter'), '[]'::jsonb)
			from public.review_invitations i where i.scholar = _target),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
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
