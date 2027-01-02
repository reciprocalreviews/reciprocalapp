--------------------------------------
-- Schema
--
-- Asking someone to review a paper reviewed here (#59, #295). They read its abstract and the
-- venue's policies, then accept, decline or say they have a conflict. Accepting seats them.
--
-- Someone without an account is invited by name and address, through a link that only the email holds.
-- They can read and decline from it signed out, and sign in to accept, which ties the invitation to
-- their account and forgets the address.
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
	-- Null while someone is invited by address and hasn't accepted
	scholar uuid default null references public.scholars (id) on delete cascade,
	-- Who was invited by address, as whoever invited them wrote it. The name stays once they accept,
	-- because someone else may have used the link. The address, in lower case, does not.
	name text not null default '' constraint review_invitations_name_check check (char_length(name)<=200),
	email text default null constraint review_invitations_email_check check (char_length(email)<=320),
	inviter uuid default null references public.scholars (id) on delete set null,
	status public.review_invitation_status not null default 'invited',
	-- Why they declined, or what their conflict is, if they said
	note text not null default '' constraint review_invitations_note_check check (char_length(note)<=1000),
	created_at timestamp with time zone not null default now(),
	-- When an answer is wanted by. It can still be accepted after this, until it is cancelled.
	reply_by timestamp with time zone not null,
	-- When the review would be due
	due_at timestamp with time zone not null,
	answered_at timestamp with time zone default null,
	-- When they were reminded, which happens once
	reminded_at timestamp with time zone default null,
	-- Whether not to remind them, and the subject and message to remind them with if someone wrote
	-- one for them in place of the venue's
	reminder_off boolean not null default false,
	reminder jsonb default null,
	reminder_writer uuid default null references public.scholars (id) on delete set null,
	-- An open invitation is to an account or to an address
	constraint review_invitations_invitee_check check (
		status<>'invited'
		or (scholar is null)<>(email is null)
	)
);

-- One open invitation per person per paper, whatever the role.
create unique index review_invitations_open_index on public.review_invitations using btree (submission, scholar)
where
	(status='invited');

create unique index review_invitations_open_email_index on public.review_invitations using btree (submission, email)
where
	(status='invited');

create index review_invitations_email_index on public.review_invitations using btree (email);

create index review_invitations_submission_index on public.review_invitations using btree (submission);

create index review_invitations_scholar_index on public.review_invitations using btree (scholar);

create index review_invitations_role_index on public.review_invitations using btree (role);

create index review_invitations_inviter_index on public.review_invitations using btree (inviter);

create index review_invitations_reminder_writer_index on public.review_invitations using btree (reminder_writer);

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

-- The links emailed to people invited by address. As in author_invitations, only a hash is kept, so
-- the secret is nowhere but the message, which is attributed to nobody so that nobody can read it
-- back. Each works until the invitation is answered or cancelled, since invitations don't expire.
create table if not exists public.review_invitation_links (
	id uuid default gen_random_uuid() not null primary key,
	invitation uuid not null references public.review_invitations (id) on delete cascade,
	-- SHA-256 of the secret in the link, in hex
	token_hash text not null constraint review_invitation_links_token_key unique,
	created_at timestamp with time zone not null default now(),
	-- The email it went out in, for whether it was delivered
	email_id uuid default null references public.emails (id) on delete set null
);

create index review_invitation_links_invitation_index on public.review_invitation_links using btree (invitation, created_at);

create index review_invitation_links_email_index on public.review_invitation_links using btree (email_id);

alter table public.review_invitation_links OWNER to postgres;

alter table public.review_invitation_links ENABLE row LEVEL SECURITY;

revoke all on table public.review_invitation_links
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Telling people
-- Email whoever this invitation is to: `_event` to an account, or `_event` with `ByEmail` after it
-- to an address, with a new link. False when nothing could be sent, because the account has no
-- address or the site doesn't know its own.
create or replace function public._write_to_invitee (_invitation uuid, _event text) returns boolean language plpgsql security definer
set
	search_path='' as $$
declare
	_origin text := btrim(coalesce(private.get_secret('site_url'), ''));
	_token text := encode(extensions.gen_random_bytes(32), 'hex');
	_i public.review_invitations;
	_to text;
	_sent uuid;
begin
	select * into _i from public.review_invitations where id = _invitation;
	_to := coalesce(_i.email, (select sc.email from public.scholars sc where sc.id = _i.scholar));
	if _to is null or (_i.email is not null and _origin = '') then
		return false;
	end if;
	-- Not the abstract, which is on the page.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select _event || case when _i.email is null then '' else 'ByEmail' end, _i.scholar, null, v.id, _to, null, null,
		jsonb_build_array(
			s.title, v.title, r.name,
			case when _i.email is null then _i.id::text else rtrim(_origin, '/') || '/invitation/' || _token end,
			to_char(_i.due_at at time zone 'UTC', 'FMMonth FMDD, YYYY'),
			to_char(_i.reply_by at time zone 'UTC', 'FMMonth FMDD, YYYY')
		)
	from public.submissions s
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _i.role
	where s.id = _i.submission
	returning id into _sent;
	if _i.email is not null then
		insert into public.review_invitation_links (invitation, token_hash, email_id)
		values (_invitation, encode(extensions.digest(_token, 'sha256'), 'hex'), _sent);
	end if;
	return true;
end;
$$;

alter function public._write_to_invitee (uuid, text) OWNER to "postgres";

revoke
execute on function public._write_to_invitee (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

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
		returning i.submission, i.role, i.scholar, i.email
	)
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewInvitationCancelled', c.scholar, null, s.venue, coalesce(c.email, sc.email), null, null,
		jsonb_build_array(s.title, v.title, r.name)
	from cancelled c
	left join public.scholars sc on sc.id = c.scholar
	join public.submissions s on s.id = c.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = c.role
	where coalesce(c.email, sc.email) is not null;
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
-- What has to be true before anyone is asked to take a role on a paper, whoever they are. Locks the
-- paper, so that it can't leave review meanwhile, nor two people ask the same person.
create or replace function public._check_inviting (
	_submission uuid,
	_role uuid,
	_due_at timestamp with time zone
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_r public.roles;
begin
	if not public.can_approve_assignment(_submission, _role) then
		raise exception 'You cannot assign this role on this submission' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	select * into _r from public.roles where id = _role;
	if not _s.hosted or _r.venueid <> _s.venue or _r.priority = 0 then
		raise exception 'Nobody is invited to this role on this submission' using errcode = '42501';
	end if;
	if _s.stage = 'withdrawn' then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif _s.stage = 'rejected' then
		raise exception 'An editor rejected this submission' using errcode = 'RR074';
	elsif _s.stage = 'decided' then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	elsif _s.status <> 'reviewing' then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	elsif public._awaiting_payment(_submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	elsif public._awaiting_check(_submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	if _due_at is null or _due_at <= now() or _due_at > now() + interval '366 days' then
		raise exception 'The review has to be due within the next year' using errcode = 'RR078';
	end if;
end;
$$;

alter function public._check_inviting (uuid, uuid, timestamp with time zone) OWNER to "postgres";

revoke
execute on function public._check_inviting (uuid, uuid, timestamp with time zone)
from
	public,
	anon,
	authenticated,
	service_role;

-- When an answer is wanted by, for someone asked now.
create or replace function public._reply_by (_submission uuid) returns timestamp with time zone language sql security definer stable
set
	search_path='' as $$
	select now() + make_interval(days => v.reply_days)
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = _submission;
$$;

alter function public._reply_by (uuid) OWNER to "postgres";

revoke
execute on function public._reply_by (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- invite_to_review: ask someone with an account to take a role on a paper. They needn't volunteer
-- for the venue. Whoever may assign the role may ask. The top role is assigned directly instead.
--
-- Someone who can't be asked is refused the same way whether they wrote the paper or have a conflict
-- with it (RR076), because the person asking may not be allowed to know its authors.
create or replace function public.invite_to_review (
	_submission uuid,
	_role uuid,
	_scholar uuid,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
begin
	perform public._check_inviting(_submission, _role, _due_at);
	if not exists (select from public.scholars sc where sc.id = _scholar) or public._is_recused(_submission, _scholar) then
		raise exception 'This person cannot be asked to review this submission' using errcode = 'RR076';
	end if;
	if exists (
		select from public.assignments a where a.submission = _submission and a.scholar = _scholar and a.approved
	) or exists (
		-- Or at their address, from before they had an account.
		select from public.review_invitations i
		where i.submission = _submission and i.status = 'invited'
			and (i.scholar = _scholar or i.email = (select lower(sc.email) from public.scholars sc where sc.id = _scholar))
	) then
		raise exception 'This person is already assigned or invited' using errcode = 'RR077';
	end if;

	insert into public.review_invitations (submission, role, scholar, inviter, reply_by, due_at)
	values (_submission, _role, _scholar, (select auth.uid()), public._reply_by(_submission), _due_at)
	returning id into _id;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	perform public._write_to_invitee(_id, 'ReviewInvited');
	perform public._use_messages(null, '{}', null);
	return _id;
end;
$$;

alter function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb) OWNER to "postgres";

revoke
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb) to authenticated;

-- invite_by_email: ask someone without an account, by name and address. If the address turns out to
-- be an account's, that account is invited instead. Refuses an address listed among the paper's
-- authors, or that already said it has a conflict, in the same words as invite_to_review.
create or replace function public.invite_by_email (
	_submission uuid,
	_role uuid,
	_name text,
	_email text,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_address text := lower(btrim(coalesce(_email, ''), E' \t\n\r'));
	_called text := btrim(coalesce(_name, ''), E' \t\n\r');
	_scholar uuid;
	_id uuid;
begin
	perform public._check_inviting(_submission, _role, _due_at);
	select sc.id into _scholar from public.scholars sc where lower(sc.email) = _address order by sc.id limit 1;
	if found then
		return public.invite_to_review(_submission, _role, _scholar, _due_at, _messages);
	end if;
	if _called = '' or char_length(_called) > 200 or char_length(_address) > 320
		or _address !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$' then
		raise exception 'Someone without an account needs a name and an email address' using errcode = 'RR081';
	end if;
	if exists (
		select from public.submission_people p where p.submission = _submission and lower(p.email) = _address
	) or exists (
		select from public.review_invitations i
		where i.submission = _submission and i.email = _address and i.status = 'conflicted'
	) then
		raise exception 'This person cannot be asked to review this submission' using errcode = 'RR076';
	end if;
	if exists (
		select from public.review_invitations i
		where i.submission = _submission and i.email = _address and i.status = 'invited'
	) then
		raise exception 'This person is already assigned or invited' using errcode = 'RR077';
	end if;
	-- Each goes to an address someone typed, so there is an end to them. Only these have a name.
	if (select count(*) from public.review_invitations i where i.submission = _submission and i.name <> '') >= 50 then
		raise exception 'This submission has had as many invitations by email as it can' using errcode = 'RR082';
	end if;

	insert into public.review_invitations (submission, role, name, email, inviter, reply_by, due_at)
	values (_submission, _role, _called, _address, (select auth.uid()), public._reply_by(_submission), _due_at)
	returning id into _id;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	-- An invitation nobody receives is worse than none.
	if not public._write_to_invitee(_id, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
	perform public._use_messages(null, '{}', null);
	return _id;
end;
$$;

alter function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
) to authenticated;

-- invite_again: email someone without an account another link, if the first went astray. The earlier
-- ones keep working.
create or replace function public.invite_again (_invitation uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot send this invitation' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	if _i.email is null then
		raise exception 'There is nobody to email here' using errcode = 'RR055';
	end if;
	if exists (
		select from public.review_invitation_links l
		where l.invitation = _invitation and l.created_at > now() - interval '1 minute'
	) then
		raise exception 'They were emailed less than a minute ago' using errcode = 'RR054';
	end if;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	if not public._write_to_invitee(_invitation, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.invite_again (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.invite_again (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_again (uuid, jsonb) to authenticated;

-- _remind_at: when someone who hasn't answered is reminded: two days before an answer is wanted, or
-- halfway there if they had less than four days.
create or replace function public._remind_at (
	_created_at timestamp with time zone,
	_reply_by timestamp with time zone
) returns timestamp with time zone language sql stable
set
	search_path='' as $$
	select _reply_by - least(interval '2 days', (_reply_by - _created_at) / 2);
$$;

alter function public._remind_at (
	timestamp with time zone,
	timestamp with time zone
) OWNER to "postgres";

revoke
execute on function public._remind_at (
	timestamp with time zone,
	timestamp with time zone
)
from
	public,
	anon,
	authenticated,
	service_role;

-- The invitations to review a paper that whoever assigns those roles needs to see: the latest to
-- each person, unless it was cancelled or accepted, which makes it an assignment. One that was
-- accepted from an emailed link is still listed, for the name it was sent to, because the account
-- that accepted may not be that person's. `remind_at` is null once there is
-- no reminder left to send, and says when it would have gone if it was turned off.
create or replace function public.paper_invitations (_submission uuid) returns table (
	id uuid,
	role uuid,
	scholar uuid,
	name text,
	email text,
	status public.review_invitation_status,
	note text,
	created_at timestamp with time zone,
	reply_by timestamp with time zone,
	due_at timestamp with time zone,
	reminded_at timestamp with time zone,
	delivery text,
	remind_at timestamp with time zone,
	reminder_off boolean,
	reminder jsonb
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.role, l.scholar, l.name, l.email, l.status, l.note, l.created_at, l.reply_by, l.due_at, l.reminded_at,
		(
			select e.delivery
			from public.review_invitation_links k
			join public.emails e on e.id = k.email_id
			where k.invitation = l.id and l.status = 'invited'
			order by k.created_at desc
			limit 1
		),
		case when l.status = 'invited' and l.reminded_at is null and l.reply_by > now()
			then public._remind_at(l.created_at, l.reply_by) end,
		l.reminder_off,
		l.reminder
	from (
		select distinct on (i.role, coalesce(i.scholar::text, i.email)) i.*
		from public.review_invitations i
		where i.submission = _submission and coalesce(i.scholar::text, i.email) is not null
		order by i.role, coalesce(i.scholar::text, i.email), i.created_at desc
	) l
	where (l.status in ('invited', 'declined', 'conflicted') or (l.status = 'accepted' and l.name <> ''))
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
create or replace function public.cancel_invitation (_invitation uuid, _messages jsonb default null) returns void language plpgsql security definer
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
	perform public._use_messages(_messages, array['ReviewInvitationCancelled'], (select auth.uid()));
	perform public._cancel_invitations(array[_invitation]);
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.cancel_invitation (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.cancel_invitation (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.cancel_invitation (uuid, jsonb) to authenticated;

--------------------------------------
-- Answering
-- What an open invitation says, to whoever holds it.
create or replace function public._invitation_says (_invitation uuid) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select jsonb_build_object(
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
	from public.review_invitations i
	join public.submissions s on s.id = i.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = i.role
	where i.id = _invitation;
$$;

alter function public._invitation_says (uuid) OWNER to "postgres";

revoke
execute on function public._invitation_says (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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
		else public._invitation_says(i.id)
	end
	from public.review_invitations i
	join public.submissions s on s.id = i.submission
	join public.venues v on v.id = s.venue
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

-- Record an answer to an open invitation, seat whoever accepted, and tell whoever asked. `_scholar`
-- is null for someone answering an emailed link signed out, who can't accept. The caller has locked
-- the paper and the invitation.
create or replace function public._record_answer (
	_invitation uuid,
	_scholar uuid,
	_status public.review_invitation_status,
	_note text
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_said text := left(btrim(coalesce(_note, ''), E' \t\n\r'), 1000);
	_i public.review_invitations;
	_existing uuid;
begin
	select * into _i from public.review_invitations where id = _invitation;
	update public.review_invitations
	set status = _status, answered_at = now(), note = case when _status = 'accepted' then '' else _said end
	where id = _invitation;

	if _status = 'accepted' then
		-- Their account has its own address, so the one typed goes, here and wherever they had
		-- answered this paper before.
		update public.review_invitations set scholar = _scholar, email = null
		where id = _invitation or (submission = _i.submission and email = _i.email);
		-- An offer or claim of theirs becomes the assignment, rather than a duplicate beside it.
		select a.id into _existing from public.assignments a
		where a.submission = _i.submission and a.role = _i.role and a.scholar = _scholar
		order by a.id limit 1 for update;
		if found then
			update public.assignments set approved = true, confirmed_at = now(), due_at = _i.due_at where id = _existing;
		else
			insert into public.assignments (venue, submission, scholar, role, offer, approved, confirmed_at, due_at)
			select s.venue, s.id, _scholar, _i.role, false, true, now(), _i.due_at
			from public.submissions s where s.id = _i.submission;
		end if;
		perform public._tell_inviter(_i.submission, _i.role, _i.inviter, 'ReviewInvitationAccepted');
	else
		if _status = 'conflicted' then
			insert into public.conflicts (submissionid, scholarid, reason)
			select _i.submission, _scholar, _said
			where _scholar is not null and not public.isAuthor(_i.submission)
			on conflict do nothing;
		end if;
		perform public._tell_inviter(_i.submission, _i.role, _i.inviter, 'ReviewInvitationDeclined');
	end if;
end;
$$;

alter function public._record_answer (uuid, uuid, public.review_invitation_status, text) OWNER to "postgres";

revoke
execute on function public._record_answer (uuid, uuid, public.review_invitation_status, text)
from
	public,
	anon,
	authenticated,
	service_role;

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
	perform public._record_answer(_invitation, _caller, _status, _note);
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

-- The invitation an emailed link opens, or null.
create or replace function public._emailed_invitation (_token text) returns uuid language sql security definer stable
set
	search_path='' as $$
	select l.invitation from public.review_invitation_links l
	where l.token_hash = encode(extensions.digest(_token, 'sha256'), 'hex');
$$;

alter function public._emailed_invitation (text) OWNER to "postgres";

revoke
execute on function public._emailed_invitation (text)
from
	public,
	anon,
	authenticated,
	service_role;

-- What an emailed link says, to anyone holding it, signed in or not, with the name it was sent to.
-- Like review_invitation, once it is no longer open it says only what became of it, and only the
-- account that accepted is told where the paper is.
create or replace function public.emailed_invitation (_token text) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select case
		when i.id is null then jsonb_build_object('state', 'invalid')
		when i.status = 'invited' then public._invitation_says(i.id) || jsonb_build_object('name', i.name)
		when i.status = 'accepted' and i.scholar = (select auth.uid()) then jsonb_build_object(
			'state', 'accepted', 'submission', s.id, 'venue_path', coalesce(v.slug, v.id::text)
		)
		else jsonb_build_object('state', i.status)
	end
	from (select public._emailed_invitation(_token) as id) l
	left join public.review_invitations i on i.id = l.id
	left join public.submissions s on s.id = i.submission
	left join public.venues v on v.id = s.venue;
$$;

alter function public.emailed_invitation (text) OWNER to "postgres";

revoke
execute on function public.emailed_invitation (text)
from
	public,
	service_role;

grant
execute on function public.emailed_invitation (text) to anon,
authenticated;

-- answer_emailed_invitation: the same answers from an emailed link. Declining, or saying there is a
-- conflict, needs no account. Accepting does, and makes the invitation the caller's, whoever it was
-- sent to; whoever asked sees both. Returns what emailed_invitation now says, or `already` for
-- someone who is on the paper, whose invitation then closes.
create or replace function public.answer_emailed_invitation (
	_token text,
	_answer public.review_invitation_status,
	_note text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_id uuid := public._emailed_invitation(_token);
	_i public.review_invitations;
	_status public.review_invitation_status := _answer;
begin
	if _answer is null or _answer not in ('accepted', 'declined', 'conflicted') then
		raise exception 'That is not an answer' using errcode = '22023';
	end if;
	if _answer = 'accepted' and _caller is null then
		raise exception 'Accepting needs an account' using errcode = '42501';
	end if;
	perform from public.submissions s
	where s.id = (select i.submission from public.review_invitations i where i.id = _id)
	for update;
	select * into _i from public.review_invitations i where i.id = _id for update;
	if not found or _i.status <> 'invited' then
		return public.emailed_invitation(_token);
	end if;
	if _answer = 'accepted' then
		if public._is_recused(_i.submission, _caller) then
			_status := 'conflicted';
		elsif exists (
			select from public.assignments a where a.submission = _i.submission and a.scholar = _caller and a.approved
		) then
			update public.review_invitations set status = 'cancelled', answered_at = now() where id = _id;
			return jsonb_build_object('state', 'already');
		else
			-- One sent to their account as well has now been answered too.
			update public.review_invitations set status = 'cancelled', answered_at = now()
			where submission = _i.submission and scholar = _caller and status = 'invited';
		end if;
	end if;
	perform public._record_answer(_id, _caller, _status, _note);
	return public.emailed_invitation(_token);
end;
$$;

alter function public.answer_emailed_invitation (text, public.review_invitation_status, text) OWNER to "postgres";

revoke
execute on function public.answer_emailed_invitation (text, public.review_invitation_status, text)
from
	public,
	service_role;

grant
execute on function public.answer_emailed_invitation (text, public.review_invitation_status, text) to anon,
authenticated;

--------------------------------------
-- Reminding
-- Remind people who haven't answered, once (_remind_at), unless that was turned off
-- (set_reminder). Someone invited by address gets a new link. Nobody is reminded after the date, or about a paper they turn out to have a conflict with. Run hourly by the
-- `remind-invitees` cron job, so that someone given a day isn't missed.
create or replace function private.remind_invitees () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	for _i in
		select i.* from public.review_invitations i
		where i.status = 'invited' and i.reminded_at is null and not i.reminder_off and i.reply_by > now()
			and now() >= public._remind_at(i.created_at, i.reply_by)
			and not public._is_recused(i.submission, i.scholar)
		order by i.reply_by
		for update skip locked
	loop
		perform public._use_messages(jsonb_build_object('ReviewReminder', _i.reminder), array['ReviewReminder'], _i.reminder_writer);
		if public._write_to_invitee(_i.id, 'ReviewReminder') then
			update public.review_invitations set reminded_at = now() where id = _i.id;
		else
			raise warning 'remind_invitees: nothing could be sent for invitation %', _i.id;
		end if;
	end loop;
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function private.remind_invitees () OWNER to "postgres";

revoke
execute on function private.remind_invitees ()
from
	public,
	anon,
	authenticated,
	service_role;

-- set_reminder: what to remind someone with, null for the venue's usual reminder, and whether to at
-- all. For whoever could cancel the invitation, until it is sent.
create or replace function public.set_reminder (_invitation uuid, _send boolean, _message jsonb) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot change this reminder' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	if _i.reminded_at is not null or _i.reply_by <= now() then
		raise exception 'There is no reminder left to change' using errcode = 'RR084';
	end if;
	update public.review_invitations
	set reminder_off = not coalesce(_send, true), reminder = public._checked_message(_message),
		reminder_writer = case when public._checked_message(_message) is not null then (select auth.uid()) end
	where id = _invitation;
end;
$$;

alter function public.set_reminder (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.set_reminder (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_reminder (uuid, boolean, jsonb) to authenticated;

--------------------------------------
-- After assigning
-- accept_offer: assign someone who offered to take a role on a paper reviewed here, or had been
-- declined, and tell them there is something to confirm before its files open. The rules on
-- approving an assignment are the table's triggers.
create or replace function public.accept_offer (_assignment uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot approve this assignment' using errcode = '42501';
	end if;
	if _a.approved or _a.completed or not exists (
		select from public.submissions s
		join public.roles r on r.id = _a.role
		where s.id = _a.submission and s.hosted and r.priority > 0
	) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	update public.assignments set approved = true where id = _assignment;
	perform public._use_messages(_messages, array['ReviewOfferAccepted'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewOfferAccepted', sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, r.name, coalesce(v.slug, v.id::text), s.id::text)
	from public.scholars sc
	join public.submissions s on s.id = _a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _a.role
	where sc.id = _a.scholar and sc.email is not null;
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.accept_offer (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.accept_offer (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.accept_offer (uuid, jsonb) to authenticated;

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
		where r.id = a.role and r.priority > 0 and a.submission = _submission and a.scholar = _caller and not a.completed
			-- What they reviewed in another role is for its editors to decide on.
			and not public._awaits_answer(a.id);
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
create or replace function public.remove_from_paper (_assignment uuid, _messages jsonb default null) returns void language plpgsql security definer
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
	if public._awaits_answer(_assignment) then
		raise exception 'Their review has to be accepted or withheld first' using errcode = 'RR094';
	end if;
	perform public._use_messages(_messages, array['RemovedFromPaper'], (select auth.uid()));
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
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.remove_from_paper (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.remove_from_paper (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.remove_from_paper (uuid, jsonb) to authenticated;
