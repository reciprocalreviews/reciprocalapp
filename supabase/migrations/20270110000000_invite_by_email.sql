-- Inviting people without accounts to review, by name and address, and reminding people once (#59, #295).

alter table public.review_invitations
alter column scholar
drop not null,
add column name text not null default '' constraint review_invitations_name_check check (char_length(name)<=200),
add column email text default null constraint review_invitations_email_check check (char_length(email)<=320),
add column reminded_at timestamp with time zone default null,
add constraint review_invitations_invitee_check check (
	status<>'invited'
	or (scholar is null)<>(email is null)
);

create unique index review_invitations_open_email_index on public.review_invitations using btree (submission, email)
where
	(status='invited');

create index review_invitations_email_index on public.review_invitations using btree (email);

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

-- Its columns change, which replacing it can't do.
drop function public.paper_invitations (uuid);

drop function public.assignment_loads (uuid, uuid[]);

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
	_due_at timestamp with time zone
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
	perform public._write_to_invitee(_id, 'ReviewInvited');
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

-- invite_by_email: ask someone without an account, by name and address. If the address turns out to
-- be an account's, that account is invited instead. Refuses an address listed among the paper's
-- authors, or that already said it has a conflict, in the same words as invite_to_review.
create or replace function public.invite_by_email (
	_submission uuid,
	_role uuid,
	_name text,
	_email text,
	_due_at timestamp with time zone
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
		return public.invite_to_review(_submission, _role, _scholar, _due_at);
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
	-- An invitation nobody receives is worse than none.
	if not public._write_to_invitee(_id, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
	return _id;
end;
$$;

alter function public.invite_by_email (uuid, uuid, text, text, timestamp with time zone) OWNER to "postgres";

revoke
execute on function public.invite_by_email (uuid, uuid, text, text, timestamp with time zone)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_by_email (uuid, uuid, text, text, timestamp with time zone) to authenticated;

-- invite_again: email someone without an account another link, if the first went astray. The earlier
-- ones keep working.
create or replace function public.invite_again (_invitation uuid) returns void language plpgsql security definer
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
	if not public._write_to_invitee(_invitation, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
end;
$$;

alter function public.invite_again (uuid) OWNER to "postgres";

revoke
execute on function public.invite_again (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_again (uuid) to authenticated;

-- The invitations to review a paper that whoever assigns those roles needs to see: the latest to
-- each person, unless it was cancelled or accepted, which makes it an assignment. One that was
-- accepted from an emailed link is still listed, for the name it was sent to, because the account
-- that accepted may not be that person's.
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
	delivery text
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
		)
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

-- Remind people who haven't answered, once: two days before an answer is wanted, or halfway there if
-- they had less than four days. Someone invited by address gets a new link. Nobody is reminded after
-- the date, or about a paper they turn out to have a conflict with. Run hourly by the
-- `remind-invitees` cron job, so that someone given a day isn't missed.
create or replace function private.remind_invitees () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
begin
	for _id in
		select i.id from public.review_invitations i
		where i.status = 'invited' and i.reminded_at is null and i.reply_by > now()
			and now() >= i.reply_by - least(interval '2 days', (i.reply_by - i.created_at) / 2)
			and not public._is_recused(i.submission, i.scholar)
		order by i.reply_by
		for update skip locked
	loop
		if public._write_to_invitee(_id, 'ReviewReminder') then
			update public.review_invitations set reminded_at = now() where id = _id;
		else
			raise warning 'remind_invitees: nothing could be sent for invitation %', _id;
		end if;
	end loop;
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

-- A reviewer's papers cap (volunteers.papers) means something only next to how many papers
-- they already have. Counting that from the client undercounted: the assignments SELECT
-- policy shows an associate editor only the submissions they handle, so a reviewer with
-- four papers across the venue could read as one of one to the editor about to invite a
-- fifth. That is how a reviewer came to be invited far past the cap they set.
--
-- SECURITY DEFINER so the count is the true one, and it returns ONLY counts: never which
-- submissions, so it reveals no more than "this person is busy". Rows:
--   (scholar, role, count, invited) -- approved, uncompleted assignments in _venue in that
--                             role, and unanswered invitations to it, which are not work yet.
--   (scholar, null, count, 0) -- the same assignments across every OTHER venue, editor seats excluded:
--                             a sole editor is seated on every submission of their venue
--                             for its whole life (see scholar_tasks), which is a standing
--                             seat rather than papers to review.
-- Rows with neither are omitted. Ordered so the client can page past PostgREST's max_rows.
--
-- Papers the caller wrote or has a conflict with are left out, or an editor could learn who
-- reviews their own paper by watching whose count changes.
--
-- plpgsql rather than sql because public.review_invitations is declared after this file.
--
-- Only someone who helps run the venue's reviewing gets rows: see can_scout_volunteers.
create or replace function public.assignment_loads (_venue uuid, _scholars uuid[]) returns table (
	scholar uuid,
	role uuid,
	count integer,
	invited integer
) language plpgsql security definer stable
set
	"search_path" to '' as $$
#variable_conflict use_column
declare
	_caller uuid := (select auth.uid());
begin
	if not public.can_scout_volunteers(_venue) then
		return;
	end if;
	return query
	select l.scholar, l.role, sum(l.active)::integer, sum(l.asked)::integer
	from (
		select a.scholar, case when a.venue = _venue then a.role end as role, 1 as active, 0 as asked
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.scholar = any (_scholars)
		  and a.approved
		  and not a.completed
		  and (a.venue = _venue or r.priority > 0)
		  and not public._is_recused(a.submission, _caller)
		union all
		select i.scholar, i.role, 0, 1
		from public.review_invitations i
		join public.submissions s on s.id = i.submission
		where i.scholar = any (_scholars)
		  and i.status = 'invited'
		  and s.venue = _venue
		  and not public._is_recused(i.submission, _caller)
	) l
	group by l.scholar, l.role
	order by 1, 2 nulls last;
end;
$$;

alter function public.assignment_loads (uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.assignment_loads (uuid, uuid[])
from
	public,
	anon;

grant
execute on function public.assignment_loads (uuid, uuid[]) to authenticated;

revoke
execute on function public.assignment_loads (_venue uuid, _scholars uuid[])
from
	service_role;

-- How many reviews each scholar has finished at the venue, for the volunteers roster's
-- track record: someone who has completed work here is the strongest evidence of fit a
-- venue has. Counts only, never which submissions, and only for the same people
-- assignment_loads answers, since the ordering it drives is shown to no one else.
-- Rows: (scholar, count) for approved, completed assignments in _venue in any role, leaving out
-- papers the caller wrote or has a conflict with, as assignment_loads does. Zero
-- counts are omitted. Ordered so the client can page past PostgREST's max_rows.
create or replace function public.completed_counts (_venue uuid, _scholars uuid[]) returns table (scholar uuid, count integer) language sql security definer stable
set
	"search_path" to '' as $$
	select a.scholar, count(*)::integer
	from public.assignments a
	where public.can_scout_volunteers(_venue)
	  and a.venue = _venue
	  and a.scholar = any (_scholars)
	  and a.approved
	  and a.completed
	  and not public._is_recused(a.submission, (select auth.uid()))
	group by a.scholar
	order by 1;
$$;

--
-- `_venue` names the venue a message is about. It sets the row's `venue`, which gives the
-- message the venue's reply address (resolve_venue_reply_to) and a footer naming the venue.
-- It is not authorized against the caller, and the residual is the one this function
-- already carries: a caller who tags mail with an unrelated venue chooses no prose and no
-- address, only that replies to their fixed template go to that venue's first admin, and
-- emails.sender records who did it.
--
-- `_submission` names the submission a notice to a venue's staff is about. Anyone recused
-- on it -- an author, or someone with a declared conflict -- is dropped from the
-- recipients here, so a client that addresses "the venue's editors" cannot tell an editor
-- about the handling of their own submission. Mail addressed TO a submission's authors
-- passes none. It only ever removes recipients, so it needs no authorization either.
create or replace function public.queue_email (
	_event text,
	_args text[] default '{}',
	_scholars uuid[] default null,
	_proposal uuid default null,
	_venue uuid default null,
	_submission uuid default null
) returns jsonb language plpgsql security definer
set
	"search_path" to 'public',
	'pg_temp' as $$
declare
	_caller uuid := (select auth.uid());
	_recipients jsonb := '[]'::jsonb;
	-- Notices that someone was assigned answer to whoever assigned them, usually an Associate
	-- Editor, not the venue's first admin: when an assignee can't find the manuscript in the
	-- venue's reviewing system yet, the person who can fix it is the one who assigned them.
	-- Resolved from the caller's own verified address, never from an argument, so no address
	-- crosses the API. Null when they have none, and resolve_venue_reply_to then gives the
	-- row the venue's address as before.
	_reply_to text := case
		when _event in ('AssignmentApproved', 'SubmissionsAssigned', 'SubmissionsAssignedEditor')
		then (select s.email from public.scholars s where s.id = _caller)
	end;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _event is null or _event = '' then
		raise exception 'An event is required';
	end if;
	-- These templates render an ARGUMENT as a clickable link (templates.ts `urlArgs`), so
	-- allowing them here would let a caller send branded mail containing a link of their
	-- choosing. They are queued only by public.request_email_verification, public._invite_author
	-- and public._write_to_invitee, which build the URL themselves.
	if _event in ('VerifyEmail', 'AuthorInvited', 'ReviewInvitedByEmail', 'ReviewReminderByEmail') then
		raise exception '% is queued only by the database', _event;
	end if;

	-- Resolve scholar recipients. Scholars with no verified contact email are skipped:
	-- scholars.email holds only verified addresses, so a null here means "not verified".
	--
	-- Silenced scholars are skipped too. This is the whole of the opt-out mechanism: the
	-- registry used to say each producer was responsible for consulting
	-- public.notification_settings itself, and exactly one of them ever did, which is why the
	-- profile could only ever offer one checkbox. Resolving it here means marking a template
	-- `optional` is genuinely all it takes.
	--
	-- A template with no public.optional_emails row is consequential, matches nothing here,
	-- and always sends -- so a template missing from the seed fails toward delivering mail.
	if _scholars is not null then
		insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
		select _event, s.id, _caller, _venue, s.email, _reply_to, null, null, to_jsonb(_args)
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event)
			and (_submission is null or not public._is_recused(_submission, s.id));

		-- The same predicate, because this is what the caller is told it sent. Reporting the
		-- unfiltered list would have the application announce "emailed 4 people" for a notice
		-- that reached one, and those counts surface to users as feedback banners.
		select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email)), '[]'::jsonb)
		into _recipients
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event)
			and (_submission is null or not public._is_recused(_submission, s.id));
	end if;

	-- Resolve a proposal's editor addresses.
	if _proposal is not null then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select _event, null, _caller, null, e, null, null, to_jsonb(_args)
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';

		select _recipients || coalesce(jsonb_agg(jsonb_build_object('name', e, 'email', e)), '[]'::jsonb)
		into _recipients
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';
	end if;

	return _recipients;
end;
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
		args = '[]'::jsonb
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
	set note = '', name = '', email = null, status = case when status = 'invited' then 'cancelled' else status end
	where scholar = _scholar or email = lower(_old_email);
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
			from public.review_invitations i where i.scholar = _target or i.email = lower(_target_email)),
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

select
	cron.schedule (
		'remind-invitees',
		'41 * * * *',
		$$select private.remind_invitees()$$
	);
