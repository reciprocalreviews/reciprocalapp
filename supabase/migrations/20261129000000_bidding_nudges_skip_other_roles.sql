-- Bidding nudges skip people who already hold a role at the venue that takes no bids.
--
-- An Associate Editor who also volunteers as a reviewer was getting the Monday bidding digest
-- and calls for bids, though as an editor they review only when asked. Both nudges now go
-- only to volunteers whose accepted roles at the venue are all biddable, judged per venue
-- (private.holds_unbiddable_role). The call-for-bids count and its send use the same
-- predicate, so the number shown before sending is still the number sent.
--
-- Each re-created function carries its revoke and grant: create or replace re-opens EXECUTE
-- to anon under Supabase's default privileges.

-- private.holds_unbiddable_role: whether the scholar holds an accepted role at the venue that
-- takes no bids, paused or not. Such a person already has a job there -- an Associate Editor
-- who also volunteers to review -- and reviews when asked rather than by bidding, so neither
-- the Monday digest nor a call for bids asks them to bid at that venue. Paused still counts:
-- a paused Associate Editor is still the venue's Associate Editor. A pending invitation does
-- not: it is not a role until it is accepted. Judged per venue, so their volunteering
-- elsewhere is unaffected.
--
-- Plain SQL and not SECURITY DEFINER, so the digest's set-based query can inline it; its
-- callers are all SECURITY DEFINER already.
create or replace function private.holds_unbiddable_role (_scholar uuid, _venue uuid) returns boolean language sql stable
set
	search_path='' as $$
	select exists (
		select 1
		from public.volunteers v
		join public.roles r on r.id = v.roleid
		where v.scholarid = _scholar
			and r.venueid = _venue
			and not r.biddable
			and v.accepted = 'accepted'
	);
$$;

alter function private.holds_unbiddable_role (uuid, uuid) OWNER to "postgres";

revoke
execute on function private.holds_unbiddable_role (uuid, uuid)
from
	public,
	anon,
	authenticated;

-- private.bidding_digest_recipients: the scholars due a look this week -- available, with a
-- verified address, volunteering for at least one biddable role at a venue where they hold no
-- role that takes no bids (see private.holds_unbiddable_role), not silenced, and neither sent
-- a digest nor found to have nothing new within _min_interval. Shared by
-- bidding_digest_candidates, which works through them, and report_bidding_digest_backlog, which
-- counts whoever is left, so the two cannot disagree about who was owed one.
create or replace function private.bidding_digest_recipients (_min_interval interval) returns table (
	id uuid,
	last text,
	sent_at timestamp with time zone
) language sql stable
set
	search_path='' as $$
	select s.id, d.fingerprint, d.sent_at
	from public.scholars s
	left join public.bidding_digests d on d.scholar = s.id
	where s.available
		and s.email is not null
		and coalesce(greatest(d.sent_at, d.checked_at), '-infinity') <= now() - _min_interval
		and exists (
			select 1
			from public.volunteers v
			join public.roles r on r.id = v.roleid and r.biddable
			where v.scholarid = s.id and v.active and v.accepted = 'accepted'
				and not private.holds_unbiddable_role (s.id, r.venueid)
		)
		and public.notification_allowed(s.id, 'BiddingDigest');
$$;

alter function private.bidding_digest_recipients (interval) OWNER to "postgres";

create or replace function public.bidding_digest_candidates (
	_limit integer default 200,
	_cap integer default 7,
	_min_interval interval default '6 days'
) returns table (
	scholar uuid,
	fingerprint text,
	total integer,
	digest jsonb
) language sql stable security definer
set
	search_path='' as $$
	with recipients as materialized (
		select r.id, r.last, r.sent_at
		from private.bidding_digest_recipients (_min_interval) r
		order by r.sent_at nulls first, r.id
		limit _limit
	),
	open_seats as materialized (
		select
			r.id as role,
			r.name as role_name,
			r.priority as role_priority,
			ve.id as venue,
			coalesce(nullif(btrim(ve.short_title), ''), ve.title) as venue_name,
			coalesce(ve.slug, ve.id::text) as venue_path,
			sub.id as submission,
			sub.title,
			sub.expertise,
			sub.created_at,
			sub.authors,
			r.desired_assignments - (
				select count(*)
				from public.assignments a
				where a.submission = sub.id and a.role = r.id and a.approved
			) as missing
		from public.roles r
		join public.venues ve on ve.id = r.venueid and ve.inactive is null
		join public.submissions sub on sub.venue = ve.id and sub.status = 'reviewing'
			and not sub.bidding_closed
		where r.biddable
	),
	candidates as (
		select
			rc.id as scholar,
			o.*,
			coalesce(m.matches, '{}') as matches
		from recipients rc
		join public.volunteers v on v.scholarid = rc.id and v.active and v.accepted = 'accepted'
		join open_seats o on o.role = v.roleid
		left join lateral (
			-- The submission's keywords the volunteer claims for this role, once each, in the
			-- submission's spelling and order.
			select array_agg(k.label order by k.ord) as matches
			from (
				select distinct on (sk.key) sk.key, sk.label, sk.ord
				from private.expertise_keys (o.expertise) sk
				where sk.key in (select vk.key from private.expertise_keys (v.expertise) vk)
				order by sk.key, sk.ord
			) k
		) m on true
		where o.missing > 0
			and not private.holds_unbiddable_role (rc.id, o.venue)
			and not coalesce(rc.id = any (o.authors), false)
			and not exists (
				select 1 from public.conflicts c where c.submissionid = o.submission and c.scholarid = rc.id
			)
			and not exists (
				select 1 from public.assignments a where a.submission = o.submission and a.scholar = rc.id
			)
	),
	ranked as (
		select
			c.*,
			row_number() over (
				partition by c.scholar, c.role
				order by c.missing desc, cardinality(c.matches) desc, c.created_at, c.submission
			) as place,
			count(*) over (partition by c.scholar, c.role) as in_group
		from candidates c
	),
	groups as (
		select
			scholar,
			jsonb_build_object(
				'venue', venue_name,
				'path', venue_path,
				'role', role_name,
				'items', jsonb_agg(
					jsonb_build_object('title', btrim(title), 'matches', to_jsonb(matches))
					order by place
				) filter (where place <= _cap),
				'more', greatest(max(in_group) - _cap, 0)
			) as grp,
			venue_name,
			role_priority
		from ranked
		group by scholar, role, venue_name, venue_path, role_name, role_priority
	),
	sets as (
		select
			scholar,
			count(*)::integer as total,
			encode(
				sha256(convert_to(string_agg(submission::text || ':' || role::text, E'\n' order by submission::text || ':' || role::text), 'UTF8')),
				'hex'
			) as fingerprint
		from candidates
		group by scholar
	)
	select
		rc.id,
		st.fingerprint,
		coalesce(st.total, 0),
		case
			when st.fingerprint is null or st.fingerprint = rc.last then null
			else (
				select jsonb_build_object('groups', jsonb_agg(g.grp order by g.venue_name, g.role_priority))
				from groups g
				where g.scholar = rc.id
			)
		end
	from recipients rc
	left join sets st on st.scholar = rc.id
	order by rc.sent_at nulls first, rc.id;
$$;

alter function public.bidding_digest_candidates (integer, integer, interval) OWNER to "postgres";

-- Explicitly revoked, not merely un-granted: Supabase's default privileges hand anon and
-- authenticated EXECUTE on every function created in `public`. See 20260831000000 and
-- supabase/tests/rls/definer_grants.sql check 5.
revoke
execute on function public.bidding_digest_candidates (integer, integer, interval)
from
	public,
	anon,
	authenticated;

grant
execute on function public.bidding_digest_candidates (integer, integer, interval) to service_role;

create or replace function public.queue_call_for_bids (_role uuid, _note text) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venueid uuid;
	_biddable boolean;
	_role_name text;
	_venue_title text;
	_venue_path text;
	_sender_name text;
	_sender_email text;
	_sender_label text;
	_recipients jsonb := '[]'::jsonb;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- The role, its venue, and whether bidding is even possible for it. A call for bids sent
	-- to a role the submissions page will not show bid buttons to is a message nobody can act
	-- on, so it is refused here rather than merely hidden in the interface.
	select r.venueid, r.biddable, r.name into _venueid, _biddable, _role_name
	from public.roles r where r.id = _role;
	if _venueid is null then
		raise exception 'Role not found';
	end if;
	if not _biddable then
		raise exception 'Bidding is not enabled for this role';
	end if;

	-- Who may ask. The same union that vets thank-you notes: the venue's admins run it, and
	-- the holders of its priority-0 role are its editors. Note isPriorityZero does not filter
	-- `active` -- it answers a question about authority, and an editor who has paused their
	-- own volunteering is still the venue's editor.
	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'You are not authorized to write to this venue''s volunteers';
	end if;

	-- An inactive venue asks nobody to bid (#42): there is nothing they could bid on.
	if public.isVenueInactive(_venueid) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;

	-- The note. Bounded like a thank-you note, and for the same reason: it is one paragraph of
	-- somebody's prose inside branded mail, not a newsletter.
	if _note is null or char_length(btrim(_note)) = 0 then
		raise exception 'A call for bids cannot be empty';
	end if;
	if char_length(_note) > 1000 then
		raise exception 'A call for bids must be at most 1000 characters';
	end if;

	-- The sender must have a verified contact address, because Reply-To is resolved to it
	-- below. This is the one notice whose entire point is that a person is asking; a reply
	-- landing in the steward inbox instead of reaching the editor who wrote it would make the
	-- message a lie about itself. Refusing is better than sending a personal letter nobody can
	-- answer, and the hint lets the interface say why rather than showing a generic failure.
	select coalesce(nullif(btrim(s.name), ''), 'An editor'), s.email
	into _sender_name, _sender_email
	from public.scholars s where s.id = _caller;
	if _sender_email is null then
		raise exception 'A call for bids replies to you, so it needs a verified contact address'
			using hint = 'unverified';
	end if;

	-- The venue's title for the prose and its path for the link -- its web address once it has
	-- one, its id until then; both resolve.
	select v.title, coalesce(v.slug, v.id::text)
	into _venue_title, _venue_path
	from public.venues v where v.id = _venueid;

	-- The sender's own word for their job here. The venue's name for its top role is data, not
	-- a fixed title -- "Editor", "Area Chair", "Associate Editor" -- and is the same reasoning
	-- NewVolunteer applies. An admin who holds no role falls back to the generic word, since
	-- there is no role name to borrow.
	select coalesce(nullif(btrim(r.name), ''), 'an editor') into _sender_label
	from public.roles r
	join public.volunteers v on v.roleid = r.id
	where r.venueid = _venueid and r.priority = 0
		and v.scholarid = _caller and v.accepted = 'accepted'
	order by r.id
	limit 1;
	_sender_label := coalesce(_sender_label, 'an administrator');

	-- N private copies, never one cc'd thread. NewVolunteer uses cc because a welcome should
	-- converge into one conversation; the opposite is true here -- these recipients are
	-- reviewers who must not learn each other's addresses, and a biddable role routinely holds
	-- more than the 50 addresses Resend accepts on a single send.
	--
	-- Skipped: anyone who has stopped volunteering (they said not now), anyone not accepted,
	-- anyone without a verified address, anyone who silenced this notice, anyone who holds a
	-- role at the venue that takes no bids (private.holds_unbiddable_role), and the sender.
	insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
	select
		'CallForBids', s.id, _caller, _venueid, s.email, _sender_email,
		-- Null so the body is rendered at send time from the registry, which is the invariant
		-- that keeps prose out of the API.
		null, null,
		-- EVERY element must be non-null: the edge function validates args as
		-- z.array(z.string()), so one JSON null makes the whole body fail to parse, the
		-- function answers 400, and pg_net swallows it -- the mail simply never arrives.
		jsonb_build_array(
			coalesce(nullif(btrim(_venue_title), ''), 'a venue'),
			_sender_name,
			_sender_label,
			btrim(_note),
			coalesce(nullif(btrim(_role_name), ''), 'a volunteer'),
			_venue_path
		)
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> _caller
		and s.email is not null
		and not private.holds_unbiddable_role (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForBids');

	-- The same predicate, because this is what the caller is told it sent.
	select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email)), '[]'::jsonb)
	into _recipients
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> _caller
		and s.email is not null
		and not private.holds_unbiddable_role (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForBids');

	-- The venue title travels back so the interface can render the subject for its "emailed X
	-- about Y" banners without looking it up again and risking a different answer. The mail
	-- itself is rendered at send time from the row; this is display copy only.
	return jsonb_build_object(
		'recipients', _recipients,
		'venue', coalesce(nullif(btrim(_venue_title), ''), 'a venue')
	);
end;
$function$;

alter function public.queue_call_for_bids (uuid, text) OWNER to "postgres";

-- The revoke travels WITH the create or replace, in the same migration: Supabase's default
-- privileges re-grant EXECUTE to anon on every function creation, so a revoke left in an
-- earlier migration is undone by this one.
revoke
execute on function public.queue_call_for_bids (uuid, text)
from
	public,
	anon;

grant
execute on function public.queue_call_for_bids (uuid, text) to authenticated;

create or replace function public.call_for_bids_status (_role uuid) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_venueid uuid;
	_eligible integer;
	_last_sent timestamptz;
	_last_sender text;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	select r.venueid into _venueid from public.roles r where r.id = _role;
	if _venueid is null then
		raise exception 'Role not found';
	end if;

	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'You are not authorized to read this venue''s call for bids';
	end if;

	select count(*) into _eligible
	from public.volunteers v
	join public.scholars s on s.id = v.scholarid
	where v.roleid = _role
		and v.active
		and v.accepted = 'accepted'
		and s.id <> (select auth.uid())
		and s.email is not null
		and not private.holds_unbiddable_role (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForBids');

	-- Venue-wide rather than per-role: a scholar often volunteers for several of a venue's
	-- roles, so "has this venue asked recently" is the question an editor is actually holding,
	-- and emails carries a venue but not a role.
	select e.time_sent, coalesce(nullif(btrim(s.name), ''), 'Someone')
	into _last_sent, _last_sender
	from public.emails e
	left join public.scholars s on s.id = e.sender
	where e.event = 'CallForBids' and e.venue = _venueid
	order by e.time_sent desc
	limit 1;

	return jsonb_build_object(
		'eligible', _eligible,
		'last_sent', _last_sent,
		'last_sender', _last_sender
	);
end;
$function$;

alter function public.call_for_bids_status (uuid) OWNER to "postgres";

revoke
execute on function public.call_for_bids_status (uuid)
from
	public,
	anon;

grant
execute on function public.call_for_bids_status (uuid) to authenticated;
