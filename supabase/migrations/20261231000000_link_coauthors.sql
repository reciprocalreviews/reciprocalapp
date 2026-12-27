-- Co-authors without an account are invited to link one, or to say that they did not write the
-- paper (#59, #291).

--------------------------------------
-- Each of a paper's authors can be named by an invitation, and can disown the paper.
alter table public.submission_people
add column id uuid default gen_random_uuid() not null constraint submission_people_id_key unique,
add column disowned_at timestamptz default null;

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
-- Dropped because it returns more than it did.
drop function public.submission_people_for (uuid);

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
	where sc.id = _s.submitter and sc.email is not null;

	-- Someone who was handling their own paper. Its editor is replaced; anyone else assigned is
	-- for the editor to settle.
	perform public._hand_off_editor(_s.id, _caller);
	if exists (
		select from public.assignments a
		where a.submission = _s.id and a.scholar = _caller and a.approved
	) then
		perform public._tell_handlers(_s.id, 'AuthorIsAssigned');
	end if;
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

--------------------------------------
-- Submitting invites everyone without an account.
create or replace function public.submit_draft (_draft uuid, _revision integer) returns jsonb language plpgsql security definer
set
	search_path='' as $function$
declare
	_caller uuid := (select auth.uid());
	_d public.submission_drafts;
	_v public.venues;
	_cost integer;
	_authors uuid[];
	_payments integer[];
	_externalid text;
	_transactions uuid[];
	_submission uuid;
begin
	if _caller is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;
	select * into _d from public.submission_drafts where id = _draft and creator = _caller for update;
	if not found then
		raise exception 'Draft not found' using errcode = 'RR049';
	end if;
	if _d.revision <> _revision then
		raise exception 'This draft was changed somewhere else' using errcode = 'RR050';
	end if;

	select * into _v from public.venues where id = _d.venue;
	if public.isVenueInactive(_v.id) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;
	if not _v.hosts_reviews then
		raise exception 'This venue does not review papers here' using errcode = 'RR047';
	end if;

	select submission_cost into _cost
	from public.submission_types where id = _d.submission_type and venue = _v.id;
	if _cost is null or btrim(_d.title) = '' or btrim(_d.abstract) = '' then
		raise exception 'A submission needs a type, a title and an abstract' using errcode = 'RR051';
	end if;
	if _d.previous is not null and not exists (
		select from public.submissions s
		where s.id = _d.previous and s.venue = _v.id and _caller = any (s.authors)
	) then
		raise exception 'That is not an earlier submission of yours here' using errcode = 'RR051';
	end if;

	-- Everyone without an account is emailed, at an address the submitter typed, so the list is
	-- bounded.
	if jsonb_array_length(_d.people) > 100 then
		raise exception 'A paper lists at most 100 authors' using errcode = 'RR051';
	end if;

	-- Who wrote it, and who pays. Only someone with an account can be charged.
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, name text, email text, affiliation text, payment integer)
		where p.scholar is null and (
			coalesce(btrim(p.name), '') = ''
			or char_length(p.name) > 200
			or char_length(p.affiliation) > 300
			or char_length(p.email) > 320
			or coalesce(btrim(p.email), '') !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$'
		)
	) then
		raise exception 'An author without an account needs a name and an email address' using errcode = 'RR051';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, email text)
		group by coalesce(p.scholar::text, lower(btrim(p.email)))
		having count(*) > 1
	) then
		raise exception 'A submission cannot list the same author more than once' using errcode = 'RR008';
	end if;
	if exists (
		select from jsonb_to_recordset(_d.people) as p (scholar uuid, payment integer)
		where p.payment < 0 or (p.scholar is null and coalesce(p.payment, 0) <> 0)
	) then
		raise exception 'Only an author with an account can pay' using errcode = 'RR007';
	end if;
	select array_agg(p.scholar order by p.ordinality), array_agg(coalesce(p.payment, 0) order by p.ordinality)
	into _authors, _payments
	from rows from (jsonb_to_recordset(_d.people) as (scholar uuid, payment integer)) with ordinality as p
	where p.scholar is not null;
	if _authors is null or not (_caller = any (_authors)) then
		raise exception 'Only one of its authors can submit a paper' using errcode = 'RR009';
	end if;
	if (select sum(x) from unnest(_payments) x) <> _cost then
		raise exception 'Author payments must add up to the submission cost of %', _cost using errcode = 'RR007';
	end if;

	-- A choice whose options have changed since it was answered needs answering again.
	if exists (
		select from public.submission_questions q
		where q.venueid = _v.id and q.required and not public._is_answer(q, _d.answers ->> q.id::text)
	) then
		raise exception 'The venue''s questions need answers' using errcode = 'RR051';
	end if;

	_externalid := public._next_manuscript_id(_v.id, _d.previous);
	_transactions := public._charge_authors(
		_caller, _v.id, _v.currency, _authors, _payments, 'Payment for submission ' || _externalid
	);

	-- Closed to volunteers, so that nobody reads the abstract before an editor has seen it.
	insert into public.submissions (
		venue, externalid, previousid, previous, submission_type,
		authors, payments, transactions, title, abstract, expertise, note,
		hosted, stage, submitter, offers_closed
	) values (
		_v.id, _externalid, (select s.externalid from public.submissions s where s.id = _d.previous),
		_d.previous, _d.submission_type, _authors, _payments, _transactions, btrim(_d.title),
		btrim(_d.abstract), nullif(btrim(_d.expertise), ''), nullif(btrim(_d.note), ''),
		true, 'submitted', _caller, true
	) returning id into _submission;
	update public.transactions set submission = _submission where id = any (_transactions);

	insert into public.submission_people (submission, position, scholar, name, email, affiliation)
	select _submission, p.ordinality, p.scholar,
		case when p.scholar is null then btrim(p.name) else '' end,
		case when p.scholar is null then lower(btrim(p.email)) end,
		case when p.scholar is null then coalesce(btrim(p.affiliation), '') else '' end
	from rows from (
		jsonb_to_recordset(_d.people) as (scholar uuid, name text, email text, affiliation text)
	) with ordinality as p;

	perform public._invite_author(p.id)
	from public.submission_people p
	where p.submission = _submission and p.scholar is null;

	insert into public.submission_answers (submission, question, kind, prompt, answer, audience, rank)
	select _submission, q.id, q.kind, q.prompt, _d.answers ->> q.id::text, q.audience, q.rank
	from public.submission_questions q
	where q.venueid = _v.id and public._is_answer(q, _d.answers ->> q.id::text);

	delete from public.submission_drafts where id = _draft;

	return jsonb_build_object(
		'submission_id', _submission,
		'externalid', _externalid,
		'editor', public._seat_editor(_submission)
	);
end;
$function$;

--------------------------------------
-- An editor who turns out to be an author is replaced as one who declares a conflict is.
create or replace function public._hand_off_editor (_submission_id uuid, _scholar uuid) returns text language plpgsql security definer
set
	search_path='' as $$
declare
	_submission record;
	_removed integer;
	_role_name text;
	_editor uuid;
	_editor_role uuid;
begin
	select s.id, s.venue, s.title, s.authors, s.status, v.title as venue_title, coalesce(v.slug, v.id::text) as venue_path, v.admins
	into _submission
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = _submission_id;

	if _submission.id is null or _submission.status = 'done' then
		return null;
	end if;

	with gone as (
		delete from public.assignments a
		using public.roles r
		where a.submission = _submission_id
			and a.scholar = _scholar
			and r.id = a.role
			and r.priority = 0
			and a.approved
			and not a.completed
		returning r.name
	)
	select count(*), max(gone.name) into _removed, _role_name from gone;

	if _removed = 0 then
		return null;
	end if;

	-- What recuses them is already recorded, so the departing editor is not eligible.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_submission.venue, _submission.authors, _submission.id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_submission.venue, _submission.id, _editor, _editor_role, false, true);

		-- Consequential: an assignment, so never silenced.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionHandedOff',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.id = _editor and sc.email is not null;
	else
		-- Everyone who could take it on: the venue's editors and admins, except the editor who
		-- stepped down, the authors, and anyone else conflicted with it.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionEditorConflicted',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.email is not null
			and sc.id in (
				select v.scholarid
				from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _submission.venue and r.priority = 0
					and v.active and v.accepted = 'accepted'
				union
				select unnest(_submission.admins)
			)
			and sc.id <> _scholar
			and not (sc.id = any(_submission.authors))
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission.id and c.scholarid = sc.id
			)
			and public.notification_allowed(sc.id, 'SubmissionEditorConflicted');
	end if;

	return coalesce(nullif(btrim(_role_name), ''), 'editor');
end;
$$;

alter function public._hand_off_editor (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._hand_off_editor (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public._hand_off_editor_on_conflict () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_role_name text := public._hand_off_editor(new.submissionid, new.scholarid);
	_caller uuid := (select auth.uid());
begin
	-- An admin who records an editor's conflict for them removed them from the submission, and
	-- the editor is told so, as when an admin removes anyone.
	if _role_name is not null and _caller is not null and _caller <> new.scholarid then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'AssignmentRemoved',
			sc.id,
			null,
			s.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(caller.name), ''), 'A venue admin'),
				coalesce(caller.email, ''),
				_role_name,
				coalesce(v.slug, v.id::text),
				s.id::text
			)
		from public.scholars sc
		join public.submissions s on s.id = new.submissionid
		join public.venues v on v.id = s.venue
		left join public.scholars caller on caller.id = _caller
		where sc.id = new.scholarid and sc.email is not null;
	end if;

	return new;
end;
$$;

--------------------------------------
-- Linking is the one change to a hosted paper's authors.
create or replace function public.enforce_submission_author_edits () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_editor boolean := exists (
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = old.id
			and a.scholar = (select auth.uid())
			and a.approved = true
			and r.priority = 0
	);
begin
	-- A co-author linking their account (accept_authorship), which changes nothing else. No client
	-- can set this.
	if current_setting('app.linking_author', true) = 'on' then
		return new;
	end if;
	-- Papers reviewed here are numbered by their venue, and submission_people lists their authors.
	if old.hosted and (
		new.externalid is distinct from old.externalid or new.authors is distinct from old.authors
	) then
		raise exception 'The manuscript ID and authors of a paper reviewed here cannot be edited'
			using errcode = 'RR053';
	end if;
	if (
		new.authors is distinct from old.authors
		or new.payments is distinct from old.payments
		or new.transactions is distinct from old.transactions
	) and not _editor then
		raise exception 'Only priority-0 assigned scholars may change the author list';
	end if;
	if new.submission_type is distinct from old.submission_type and not _editor then
		raise exception 'Only the submission''s editor may change its type';
	end if;
	if old.status = 'done' and not _editor and (
		new.externalid is distinct from old.externalid
		or new.previousid is distinct from old.previousid
		or new.previous is distinct from old.previous
		or new.title is distinct from old.title
		or new.expertise is distinct from old.expertise
		or new.note is distinct from old.note
	) then
		raise exception 'This submission is done, so only its editor can change it'
			using errcode = 'RR032';
	end if;
	if new.previous is not null and new.previous is distinct from old.previous and (
		new.previous = old.id
		or not exists (
			select 1 from public.submissions p where p.id = new.previous and p.venue = old.venue
		)
	) then
		raise exception 'A previous submission must be another submission at the same venue';
	end if;
	return new;
end;
$$;

--------------------------------------
-- No client may queue an email whose link is an argument.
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
	-- choosing. They are queued only by public.request_email_verification and
	-- public._invite_author, which build the URL themselves.
	if _event in ('VerifyEmail', 'AuthorInvited') then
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

--------------------------------------
-- Erasure covers invitations.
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

	-- Invitations to link this account, or sent to their address. The messages are attributed to
	-- nobody and hold a working link, so the pass over emails below would miss them.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where event = 'AuthorInvited' and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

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
