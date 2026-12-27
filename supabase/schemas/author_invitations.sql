--------------------------------------
-- Schema
--
-- Invitations to people listed on a paper by name and address, to link their account or say that
-- they didn't write it (#59, #291).
--
-- Built like email_verifications: the secret exists only in the emailed link, and this holds its
-- hash. One row per message sent, so that every link still in date works, and erasure can find
-- every message. Not audited, since it holds a credential's hash.
create table if not exists public.author_invitations (
	id uuid default gen_random_uuid() not null primary key,
	person uuid not null references public.submission_people (id) on delete cascade,
	-- sha256 hex hash of the secret in the link
	token_hash text not null constraint author_invitations_token_key unique,
	created_at timestamptz not null default now(),
	-- Also stated in the AuthorInvited template.
	expires_at timestamptz not null default (now()+interval '30 days'),
	-- Null once the message is gone, never shown to a client
	email_id uuid default null references public.emails (id) on delete set null
);

create index author_invitations_person_index on public.author_invitations using btree (person, created_at);

create index author_invitations_email_index on public.author_invitations using btree (email_id);

alter table public.author_invitations OWNER to postgres;

alter table public.author_invitations ENABLE row LEVEL SECURITY;

-- Reached only through the functions below.
revoke all on table public.author_invitations
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Reading a paper's authors
-- Everyone who wrote a paper, for whoever may know who its authors are. Addresses, and what
-- became of an invitation, only for the authors themselves and the people editing it.
create or replace function public.submission_people_for (_submission uuid) returns table (
	id uuid,
	"position" integer,
	scholar uuid,
	name text,
	email text,
	affiliation text,
	disowned boolean,
	invited_at timestamptz,
	invitation_expired boolean,
	delivery text,
	submitted boolean
) language sql security definer stable
set
	search_path='' as $$
	select p.id, p.position, p.scholar, p.name,
		case when x.insider then p.email end,
		p.affiliation,
		case when x.insider then p.disowned_at is not null end,
		case when x.insider then i.created_at end,
		case when x.insider then i.expires_at < now() end,
		case when x.insider then e.delivery end,
		case when x.insider then coalesce(p.scholar = s.submitter, false) end
	from public.submission_people p
	join public.submissions s on s.id = p.submission
	cross join (
		select public.isAuthor(_submission) or public._edits_submission(_submission) as insider
	) x
	left join lateral (
		select n.created_at, n.expires_at, n.email_id
		from public.author_invitations n
		where n.person = p.id and p.scholar is null
		order by n.created_at desc
		limit 1
	) i on true
	left join public.emails e on e.id = i.email_id
	where p.submission = _submission
		and public.can_see_submission_authors(_submission)
	order by p.position;
$$;

alter function public.submission_people_for (uuid) OWNER to "postgres";

revoke
execute on function public.submission_people_for (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.submission_people_for (uuid) to authenticated;

--------------------------------------
-- Inviting
-- _invite_author: email someone a new link. The caller has been authorized. The message is
-- attributed to nobody, so that nobody can read the link back out of public.emails. It names
-- the paper, the venue and who listed them, and never the abstract. Does nothing where the site
-- has no address to link to, which leaves the entry uninvited rather than failing a submission.
create or replace function public._invite_author (_person uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_origin text := private.get_secret('site_url');
	_token text := encode(extensions.gen_random_bytes(32), 'hex');
	_email uuid := gen_random_uuid();
begin
	if coalesce(_origin, '') = '' then
		return;
	end if;
	insert into public.emails (id, event, scholar, sender, venue, email, subject, message, args)
	select _email, 'AuthorInvited', null, null, s.venue, p.email, null, null,
		jsonb_build_array(
			rtrim(_origin, '/') || '/authorship/' || _token,
			s.title,
			v.title,
			coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = s.submitter), 'One of its authors')
		)
	from public.submission_people p
	join public.submissions s on s.id = p.submission
	join public.venues v on v.id = s.venue
	where p.id = _person;

	insert into public.author_invitations (person, token_hash, email_id)
	values (_person, encode(extensions.digest(_token, 'sha256'), 'hex'), _email);
end;
$$;

alter function public._invite_author (uuid) OWNER to "postgres";

revoke
execute on function public._invite_author (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- invite_author: send another, for any of the paper's authors. Once a minute at most, because
-- each one emails an address an author typed.
create or replace function public.invite_author (_person uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_p public.submission_people;
begin
	select * into _p from public.submission_people where id = _person for update;
	if not found or not public.isAuthor(_p.submission) then
		raise exception 'Only a paper''s authors can invite its other authors' using errcode = '42501';
	end if;
	if _p.scholar is not null or _p.email is null or _p.disowned_at is not null then
		raise exception 'There is nobody to invite here' using errcode = 'RR055';
	end if;
	if exists (
		select from public.author_invitations i
		where i.person = _person and i.created_at > now() - interval '1 minute'
	) then
		raise exception 'They were emailed less than a minute ago' using errcode = 'RR054';
	end if;
	perform public._invite_author(_person);
end;
$$;

alter function public.invite_author (uuid) OWNER to "postgres";

revoke
execute on function public.invite_author (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_author (uuid) to authenticated;

--------------------------------------
-- Answering
-- _invited_person: whose link this is and whether it can still be used: 'open', 'linked',
-- 'declined', 'expired' or 'invalid'.
create or replace function public._invited_person (_token text) returns table (person uuid, state text) language sql security definer stable
set
	search_path='' as $$
	select f.person, coalesce(f.state, 'invalid')
	from (select 1) one
	left join (
		select p.id as person, case
			when p.disowned_at is not null then 'declined'
			when p.scholar is not null then 'linked'
			when i.expires_at < now() then 'expired'
			else 'open'
		end as state
		from public.author_invitations i
		join public.submission_people p on p.id = i.person
		where i.token_hash = encode(extensions.digest(_token, 'sha256'), 'hex')
	) f on true;
$$;

alter function public._invited_person (text) OWNER to "postgres";

revoke
execute on function public._invited_person (text)
from
	public,
	anon,
	authenticated,
	service_role;

-- authorship_invitation: what the page a link opens says. Changes nothing, because mail scanners
-- open links. Anyone holding the link may read it; the paper is named only while it can be used.
create or replace function public.authorship_invitation (_token text) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select jsonb_build_object('state', i.state) || coalesce((
		select jsonb_build_object(
			'title', s.title,
			'venue', v.title,
			'name', p.name,
			'submitter', (select c.name from public.scholars c where c.id = s.submitter)
		)
		from public.submission_people p
		join public.submissions s on s.id = p.submission
		join public.venues v on v.id = s.venue
		where p.id = i.person and i.state = 'open'
	), '{}'::jsonb)
	from public._invited_person(_token) i;
$$;

alter function public.authorship_invitation (text) OWNER to "postgres";

revoke
execute on function public.authorship_invitation (text)
from
	public,
	service_role;

grant
execute on function public.authorship_invitation (text) to anon,
authenticated;

-- _tell_handlers: email whoever handles a paper, which is its seated editor, or everyone who
-- could be when it has none. Never someone recused from it. Attributed to nobody, since a
-- message's sender can read who received it, and an author may not know who edits their paper.
create or replace function public._tell_handlers (_submission uuid, _event text) returns void language sql security definer
set
	search_path='' as $$
	with seated as (
		select a.scholar
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority = 0
			and not public._is_recused(_submission, a.scholar)
	), handlers as (
		select scholar from seated
		union
		select x.scholar
		from (
			select v.scholarid as scholar
			from public.volunteers v
			join public.roles r on r.id = v.roleid
			join public.submissions s on s.venue = r.venueid
			where s.id = _submission and r.priority = 0 and v.active and v.accepted = 'accepted'
			union
			select unnest(ve.admins)
			from public.venues ve
			join public.submissions s on s.venue = ve.id
			where s.id = _submission
		) x
		where not exists (select from seated) and not public._is_recused(_submission, x.scholar)
	)
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select _event, sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text)
	from handlers h
	join public.scholars sc on sc.id = h.scholar
	join public.submissions s on s.id = _submission
	join public.venues v on v.id = s.venue
	where sc.email is not null;
$$;

alter function public._tell_handlers (uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_handlers (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- _stop_handling: settle what a new author was doing on their own paper. Its editor is replaced;
-- anyone else assigned is for the editor to settle.
create or replace function public._stop_handling (_submission uuid, _scholar uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform public._hand_off_editor(_submission, _scholar);
	if exists (
		select from public.assignments a
		where a.submission = _submission and a.scholar = _scholar and a.approved
	) then
		perform public._tell_handlers(_submission, 'AuthorIsAssigned');
	end if;
end;
$$;

alter function public._stop_handling (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._stop_handling (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- accept_authorship: link the caller's account to the entry a link was sent for. They become an
-- author with nothing to pay, which recuses them at once from handling the paper. Returns the
-- state the link is now in, or 'already' when they are listed under this account already.
create or replace function public.accept_authorship (_token text) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_person uuid;
	_state text;
	_p public.submission_people;
	_s public.submissions;
	_path text;
	_result jsonb;
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	select i.person into _person from public._invited_person(_token) i;
	select * into _p from public.submission_people where id = _person for update;
	-- Read again now that nobody else can answer it.
	select i.state into _state from public._invited_person(_token) i;
	select * into _s from public.submissions where id = _p.submission for update;
	select coalesce(v.slug, v.id::text) into _path from public.venues v where v.id = _s.venue;
	_result := jsonb_build_object('state', 'linked', 'submission', _s.id, 'venue', _path);

	if _p.scholar = _caller and _state = 'linked' then
		return _result;
	end if;
	if _state <> 'open' then
		return jsonb_build_object('state', _state);
	end if;
	if _caller = any (_s.authors) then
		return jsonb_build_object('state', 'already');
	end if;

	-- Their account has their name and address, so the ones an author typed go.
	update public.submission_people
	set scholar = _caller, name = '', email = null, affiliation = ''
	where id = _p.id;
	perform set_config('app.linking_author', 'on', true);
	update public.submissions
	set authors = authors || _caller,
		payments = payments || 0,
		transactions = transactions || '00000000-0000-0000-0000-000000000000'::uuid
	where id = _s.id;
	perform set_config('app.linking_author', '', true);

	-- So that a link that reached the wrong person is noticed.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'AuthorLinked', sc.id, _caller, _s.venue, sc.email, null, null,
		jsonb_build_array(
			_s.title, _path, _s.id::text,
			coalesce((select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller), 'Someone'),
			coalesce((select c.orcid from public.scholars c where c.id = _caller), '')
		)
	from public.scholars sc
	where sc.id = _s.submitter and sc.id = any (_s.authors) and sc.email is not null;

	perform public._stop_handling(_s.id, _caller);
	return _result;
end;
$$;

alter function public.accept_authorship (text) OWNER to "postgres";

revoke
execute on function public.accept_authorship (text)
from
	public,
	anon,
	service_role;

grant
execute on function public.accept_authorship (text) to authenticated;

-- decline_authorship: whoever holds the link says they did not write the paper. Needs no account.
create or replace function public.decline_authorship (_token text) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_person uuid;
	_state text;
	_submission uuid;
begin
	select i.person into _person from public._invited_person(_token) i;
	select p.submission into _submission from public.submission_people p where p.id = _person for update;
	select i.state into _state from public._invited_person(_token) i;
	if _state <> 'open' then
		return jsonb_build_object('state', _state);
	end if;
	update public.submission_people set disowned_at = now() where id = _person;
	perform public._tell_handlers(_submission, 'AuthorDisowned');
	return jsonb_build_object('state', 'declined');
end;
$$;

alter function public.decline_authorship (text) OWNER to "postgres";

revoke
execute on function public.decline_authorship (text)
from
	public,
	service_role;

grant
execute on function public.decline_authorship (text) to anon,
authenticated;

-- disclaim_authorship: the same, from someone listed by their account. They remain listed, and
-- recused, until an editor settles it. Not for whoever submitted the paper.
create or replace function public.disclaim_authorship (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	update public.submission_people p
	set disowned_at = now()
	from public.submissions s
	where s.id = _submission and p.submission = s.id
		and p.scholar = (select auth.uid())
		and s.submitter is distinct from p.scholar
		and p.disowned_at is null;
	if not found then
		raise exception 'You are not listed here by someone else' using errcode = '42501';
	end if;
	perform public._tell_handlers(_submission, 'AuthorDisowned');
end;
$$;

alter function public.disclaim_authorship (uuid) OWNER to "postgres";

revoke
execute on function public.disclaim_authorship (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.disclaim_authorship (uuid) to authenticated;
