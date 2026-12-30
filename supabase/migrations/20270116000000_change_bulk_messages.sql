-- Lets people change the emails that bulk actions, volunteering and running a venue send (#328).

-- Replaced by ones that take the emails someone changed.
drop function public.add_to_role (uuid, uuid[]);

drop function public.add_to_role_and_match (uuid, text, uuid, uuid);

drop function public.remove_volunteer (uuid);

drop function public.queue_call_for_volunteers (uuid, text);

drop function public.close_submissions (uuid, uuid[], boolean, text, text);

--------------------------------------
-- add_to_role: whoever staffs the role (see can_staff_role), having confirmed each scholar
-- agreed to it, seats them in it with no invitation to accept. This is the invite form's
-- "They already agreed" path.
--
-- Someone with no record here is seated by create_volunteer. Someone invited who never
-- answered is seated on their behalf (_enroll_volunteer). They agreed some other way, and
-- until they clicked accept they could not be assigned to anything.
--
-- A declined invitation is refused (RR027), as in add_to_role_and_match: the person said no
-- on the platform. A record that is already accepted is refused too (RR004), paused ones
-- included. Pausing was the volunteer's own choice, and this form brings people in rather
-- than overriding them.
--
-- The whole list is one transaction, so a refusal partway through seats nobody.
create or replace function public.add_to_role (
	_role uuid,
	_scholars uuid[],
	_messages jsonb default null
) returns uuid[] language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_scholar uuid;
	_v public.volunteers;
	_ids uuid[] := '{}';
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	if not public.can_staff_role(_role) then
		raise exception 'Only those who approve this role may add someone to it';
	end if;

	if coalesce(cardinality(_scholars), 0) = 0 then
		raise exception 'Nobody to add to this role';
	end if;

	-- Everyone added is told in the words written for this once, if there are any (#328).
	perform public._use_messages(_messages, array['RoleEnrolled'], _caller);
	for _scholar in select distinct s from unnest(_scholars) as s loop
		select * into _v from public.volunteers where scholarid = _scholar and roleid = _role;
		if not found then
			-- Seats, grants any welcome tokens, and emails RoleEnrolled.
			_ids := _ids || (public.create_volunteer(_scholar, _role, true, true, null) ->> 'volunteer_id')::uuid;
		elsif _v.accepted = 'invited' then
			perform public._enroll_volunteer(_caller, _v.id);
			_ids := _ids || _v.id;
		elsif _v.accepted = 'declined' then
			raise exception 'They declined this role, so they cannot be added to it'
				using errcode = 'RR027';
		else
			raise exception 'Already volunteered for this role' using errcode = 'RR004';
		end if;
	end loop;

	perform public._use_messages(null, '{}', null);

	return _ids;
end;
$$;

alter function public.add_to_role (uuid, uuid[], jsonb) OWNER to "postgres";

revoke
execute on function public.add_to_role (uuid, uuid[], jsonb)
from
	public,
	anon;

grant
execute on function public.add_to_role (uuid, uuid[], jsonb) to authenticated;

revoke
execute on function public.add_to_role (uuid, uuid[], jsonb)
from
	service_role;

--------------------------------------
-- add_to_role_and_match: whoever staffs the role (see can_staff_role), having confirmed the
-- scholar agreed to it, seats them in it and matches them to the name in one step.
--
-- match_assignments requires an accepted volunteer, which used to mean inviting the person
-- and waiting for them to accept before anything could be matched. Whoever staffs a role may
-- already seat someone directly (create_volunteer with _accepted), and the interface asks them to
-- confirm the person agreed before calling this, so the two steps become one transaction:
-- nobody ends up in a role with nothing matched, or matched with no role.
--
-- An existing record is reused rather than duplicated: an unanswered invitation becomes an
-- acceptance, since agreeing is what the caller is confirming, and a paused one is resumed.
-- A declined invitation is refused (RR027). The person said no on the platform, and an
-- admin's word that they agreed elsewhere should not silently override that.
create or replace function public.add_to_role_and_match (
	_venue uuid,
	_name text,
	_role uuid,
	_scholar uuid,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_v public.volunteers;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	if not exists (select 1 from public.roles r where r.id = _role and r.venueid = _venue) then
		raise exception 'That role does not belong to this venue';
	end if;

	if not public.can_staff_role(_role) then
		raise exception 'Only those who approve this role may add someone to it';
	end if;

	perform public._use_messages(_messages, array['RoleEnrolled'], _caller);
	select * into _v from public.volunteers where scholarid = _scholar and roleid = _role;

	if not found then
		-- Seats, grants any welcome tokens, and emails RoleEnrolled.
		perform public.create_volunteer(_scholar, _role, true, true, null);
	elsif _v.accepted = 'declined' then
		raise exception 'They declined this role, so they cannot be added to it'
			using errcode = 'RR027';
	elsif _v.accepted = 'invited' or not _v.active then
		-- Accepts or resumes, grants any first-role welcome tokens, and emails RoleEnrolled.
		perform public._enroll_volunteer(_caller, _v.id);
	end if;

	perform public._use_messages(null, '{}', null);

	return public.match_assignments(_venue, _name, _role, _scholar);
end;
$$;

alter function public.add_to_role_and_match (uuid, text, uuid, uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.add_to_role_and_match (uuid, text, uuid, uuid, jsonb)
from
	public,
	anon;

grant
execute on function public.add_to_role_and_match (uuid, text, uuid, uuid, jsonb) to authenticated;

revoke
execute on function public.add_to_role_and_match (uuid, text, uuid, uuid, jsonb)
from
	service_role;

--------------------------------------
-- remove_volunteer: a venue's leaders mark another scholar's volunteer record inactive.
--
-- Leaving a role was always possible (a volunteer toggles their own `active`), but
-- nobody could take someone else out of one: the UPDATE policy admits only the
-- volunteering scholar, and DELETE is refused outright because the row is what keeps
-- the welcome grant one-time. So this deactivates rather than deletes, exactly as
-- stopping does, and the volunteer may resume afterwards just as they could after
-- stopping themselves. It is a statement that the venue is not counting on them, not
-- a ban.
--
-- Authorized for venue admins and for holders of the venue's top-priority role, who
-- oversee every other role. SECURITY DEFINER because the UPDATE policy would refuse
-- them. Callers may not remove themselves (that is Stop, which tells the venue rather
-- than the volunteer), and only accepted records can be removed: an invitation is
-- answered by the person invited, not withdrawn from under them.
--
-- The volunteer is told. Consequential: a commitment changed without their asking,
-- the mirror of RoleEnrolled. Best effort, like create_volunteer's notice -- the
-- deactivation is what must not be lost.
create or replace function public.remove_volunteer (_volunteer_id uuid, _messages jsonb default null) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_v public.volunteers;
	_venueid uuid;
	_notified boolean := false;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select * into _v from public.volunteers where id = _volunteer_id;
	if not found then
		raise exception 'Volunteer record not found';
	end if;
	select venueid into _venueid from public.roles where id = _v.roleid;

	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'Only venue admins and the top role may remove volunteers';
	end if;
	if _caller = _v.scholarid then
		raise exception 'Stop volunteering instead of removing yourself';
	end if;
	if _v.accepted <> 'accepted' then
		raise exception 'Only accepted volunteers can be removed';
	end if;

	-- Already inactive: nothing changes, and nobody needs telling twice.
	if not _v.active then
		return jsonb_build_object('volunteer_id', _volunteer_id, 'notified', false);
	end if;

	update public.volunteers set active = false where id = _volunteer_id;

	-- Outside the block below, so a message that can't be sent is refused rather than dropped.
	perform public._use_messages(_messages, array['RoleRemoved'], _caller);

	begin
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'RoleRemoved', s.id, _caller, _venueid, s.email, null, null,
			to_jsonb(array[
				r.name,
				v.title,
				coalesce(v.slug, v.id::text),
				s.id::text
			])
		from public.scholars s, public.roles r, public.venues v
		where s.id = _v.scholarid
			and r.id = _v.roleid
			and v.id = _venueid
			and s.email is not null;
		_notified := found;
	exception when others then
		raise warning 'remove_volunteer: volunteer % was removed but could not be notified: % (%)',
			_volunteer_id, sqlerrm, sqlstate;
	end;

	perform public._use_messages(null, '{}', null);

	return jsonb_build_object('volunteer_id', _volunteer_id, 'notified', _notified);
end;
$function$;

revoke
execute on function public.remove_volunteer (uuid, jsonb)
from
	public,
	anon;

grant
execute on function public.remove_volunteer (uuid, jsonb) to authenticated;

revoke
execute on function public.remove_volunteer (uuid, jsonb)
from
	service_role;

--------------------------------------
-- queue_call_for_volunteers: a venue's editor writes to the volunteers of one role that takes offers,
-- asking them to come and volunteer.
--
-- This is the only mail RR sends that a person composes rather than an event triggers.
-- Everything else in the registry fires on something having already happened; nothing said
-- "we are short of offers and would like you to look", so a program chair's only recourse was
-- to export the volunteer list and mail it from outside RR -- losing the opt-out, the mail
-- log, the delivery tracking and the data download in one step.
--
-- It does NOT break the rule that a caller may not author a body. `_note` becomes ONE
-- template argument: the subject, the attribution, the "why you got this" line and the link
-- are owned by the CallForVolunteers template and rendered at send time, and renderEmail escapes
-- the argument and defangs any URL scheme in it. So a caller chooses what one paragraph says
-- and nothing else -- not the subject, not the recipients, not a link. That is a stricter
-- contract than queue_thanks_emails, the only other template a person writes into, which
-- takes a fully pre-rendered subject and body.
--
-- Unlike queue_email, this authorizes against the venue. queue_email's documented residual is
-- that any authenticated caller may send any template to any scholar id; that is bounded
-- because the caller supplies no prose. Here the caller supplies prose, so the missing check
-- is not affordable and the venue relationship is verified before anything is written.
--
-- Returns {recipients: [{name, email}], venue: title}. The recipients are who was actually
-- reached rather than who was asked for -- a volunteer with no verified address, or one who
-- has silenced this notice, is skipped here and must not be counted in the banner. The title
-- rides along so the interface can label those banners without a second lookup.
create or replace function public.queue_call_for_volunteers (
	_role uuid,
	_note text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venueid uuid;
	_takes_offers boolean;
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

	-- The role, its venue, and whether volunteering is even possible for it. A call for volunteers sent
	-- to a role the submissions page will not show offer buttons to is a message nobody can act
	-- on, so it is refused here rather than merely hidden in the interface.
	select r.venueid, r.takes_offers, r.name into _venueid, _takes_offers, _role_name
	from public.roles r where r.id = _role;
	if _venueid is null then
		raise exception 'Role not found';
	end if;
	if not _takes_offers then
		raise exception 'Volunteering is not enabled for this role';
	end if;

	-- Who may ask. The same union that vets thank-you notes: the venue's admins run it, and
	-- the holders of its priority-0 role are its editors. Note isPriorityZero does not filter
	-- `active` -- it answers a question about authority, and an editor who has paused their
	-- own volunteering is still the venue's editor.
	if not (public.isAdmin(_venueid) or public.isPriorityZero(_venueid)) then
		raise exception 'You are not authorized to write to this venue''s volunteers';
	end if;

	-- An inactive venue asks nobody to volunteer (#42): there is nothing they could volunteer for.
	if public.isVenueInactive(_venueid) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;

	-- The note. Bounded like a thank-you note, and for the same reason: it is one paragraph of
	-- somebody's prose inside branded mail, not a newsletter.
	if _note is null or char_length(btrim(_note)) = 0 then
		raise exception 'A call for volunteers cannot be empty';
	end if;
	if char_length(_note) > 1000 then
		raise exception 'A call for volunteers must be at most 1000 characters';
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
		raise exception 'A call for volunteers replies to you, so it needs a verified contact address'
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
	-- reviewers who must not learn each other's addresses, and a role that takes offers routinely holds
	-- more than the 50 addresses Resend accepts on a single send.
	--
	-- Skipped: anyone who has stopped volunteering (they said not now), anyone not accepted,
	-- anyone without a verified address, anyone who silenced this notice, anyone who holds a
	-- role at the venue that takes no offers (private.holds_role_without_offers), and the sender.
	perform public._use_messages(_messages, array['CallForVolunteers'], _caller);
	insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
	select
		'CallForVolunteers', s.id, _caller, _venueid, s.email, _sender_email,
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
		and not private.holds_role_without_offers (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForVolunteers');
	perform public._use_messages(null, '{}', null);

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
		and not private.holds_role_without_offers (s.id, _venueid)
		and public.notification_allowed(s.id, 'CallForVolunteers');

	-- The venue title travels back so the interface can render the subject for its "emailed X
	-- about Y" banners without looking it up again and risking a different answer. The mail
	-- itself is rendered at send time from the row; this is display copy only.
	return jsonb_build_object(
		'recipients', _recipients,
		'venue', coalesce(nullif(btrim(_venue_title), ''), 'a venue')
	);
end;
$function$;

alter function public.queue_call_for_volunteers (uuid, text, jsonb) OWNER to "postgres";

-- The revoke travels WITH the create or replace, in the same migration: Supabase's default
-- privileges re-grant EXECUTE to anon on every function creation, so a revoke left in an
-- earlier migration is undone by this one.
revoke
execute on function public.queue_call_for_volunteers (uuid, text, jsonb)
from
	public,
	anon;

grant
execute on function public.queue_call_for_volunteers (uuid, text, jsonb) to authenticated;

revoke
execute on function public.queue_call_for_volunteers (uuid, text, jsonb)
from
	service_role;

-- _tell_closed: email everyone a submission closed in bulk concerns: whoever was paid, whoever
-- was removed unpaid, and its authors. `_messages` has the wording of any changed for this once;
-- several submissions share it, each filled in with its own details. Returns each email's event,
-- details and recipients.
create or replace function public._tell_closed (
	_submission uuid,
	_payouts jsonb,
	_removed jsonb,
	_messages jsonb,
	_closer uuid
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_title text;
	_authors uuid[];
	_venue uuid;
	_venue_title text;
	_path text;
	_told jsonb := '[]'::jsonb;
	_email record;
begin
	select coalesce(s.title, ''), s.authors, v.id, coalesce(v.title, ''), coalesce(v.slug, v.id::text)
	into _title, _authors, _venue, _venue_title, _path
	from public.submissions s join public.venues v on v.id = s.venue
	where s.id = _submission;

	perform public._use_messages(
		_messages, array['WorkCompensated', 'AssignmentClosedUnpaid', 'SubmissionDone'], _closer
	);
	for _email in
		select 'WorkCompensated' as event, array[(p ->> 'scholar_id')::uuid] as scholars,
			array[coalesce(p ->> 'role_name', ''), p ->> 'amount', _path, _submission::text] as args
		from jsonb_array_elements(coalesce(_payouts, '[]'::jsonb)) p
		union all
		-- Not of one's own seat.
		select 'AssignmentClosedUnpaid', array[(r ->> 'scholar_id')::uuid],
			array[coalesce(c.name, ''), coalesce(c.email, ''), coalesce(r ->> 'role_name', ''), _title, _venue_title, _path]
		from jsonb_array_elements(_removed) r, public.scholars c
		where c.id = _closer and (r ->> 'scholar_id')::uuid <> _closer
		union all
		select 'SubmissionDone', _authors, array[_title, _venue_title, _path, _submission::text]
		where cardinality(_authors) > 0
	loop
		_told := _told || jsonb_build_object(
			'event', _email.event,
			'args', to_jsonb(_email.args),
			'recipients', public.queue_email(_email.event, _email.args, _email.scholars, null, _venue, null)
		);
	end loop;
	perform public._use_messages(null, '{}', null);
	return _told;
end;
$$;

alter function public._tell_closed (uuid, jsonb, jsonb, jsonb, uuid) OWNER to "postgres";

revoke
execute on function public._tell_closed (uuid, jsonb, jsonb, jsonb, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- bulk_emails: what closing or refunding these submissions would send, for showing before it is
-- done (#328): each email, how many of it, and the details of the first. `_action` is
-- closePayEditors, closePayNobody or refund.
--
-- It says how many, not to whom: someone who runs the venue may have no part in these papers.
-- Submissions the action would leave alone are left out, as are people who can't be emailed. A
-- hint, since anything may change before the action, which checks everything again.
create or replace function public.bulk_emails (_venue uuid, _submissions uuid[], _action text) returns table (event text, count integer, args jsonb) language plpgsql security definer stable
set
	search_path='' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
begin
	return query
	with open as (
		select s.*, v.title as venue_title, coalesce(v.slug, v.id::text) as path
		from public.submissions s
		join public.venues v on v.id = s.venue
		where s.venue = _venue and s.id = any(_submissions)
			and not (_caller = any(s.authors)) and not public.isConflicted(s.id)
	),
	closing as (
		select o.* from open o
		where _action in ('closePayEditors', 'closePayNobody') and o.status <> 'done'
			and not (_action = 'closePayEditors' and exists (
				select from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = o.id and a.approved and not a.completed and r.priority = 0
					and public._assignment_pay(a.id) is null
			))
	),
	seats as (
		select a.id, a.scholar, r.name as role, r.priority = 0 and _action = 'closePayEditors' as paid,
			c.id as submission, c.title, c.venue_title, c.path
		from closing c
		join public.assignments a on a.submission = c.id and a.approved and not a.completed
		join public.roles r on r.id = a.role
	),
	refunding as (
		select o.* from open o
		where _action = 'refund' and o.stage is distinct from 'rejected' and o.stage is distinct from 'withdrawn'
			and not exists (select from public.assignments a where a.submission = o.id and a.completed)
	),
	refunds as (
		select f.id, f.title, f.externalid, f.path, t.from_scholar as scholar,
			sum(case when t.status = 'approved' and t.to_venue = _venue then public._live_amount(t.currency, t.amount) else 0 end) as amount
		from refunding f
		join public.transactions t on t.id = any(f.transactions)
		where t.from_scholar = any(f.authors) and (
			t.status = 'proposed' or (t.status = 'approved' and t.to_venue = _venue and t.amount > 0)
		)
		group by f.id, f.title, f.externalid, f.path, t.from_scholar
	),
	mail as (
		select 1 as n, 'WorkCompensated' as event, x.scholar, x.submission,
			array[x.role, public._assignment_pay(x.id)::text, x.path, x.submission::text] as args
		from seats x where x.paid
		union all
		select 2, 'AssignmentClosedUnpaid', x.scholar, x.submission,
			array[coalesce(me.name, ''), coalesce(me.email, ''), x.role, coalesce(x.title, ''), x.venue_title, x.path]
		from seats x, public.scholars me
		where not x.paid and me.id = _caller and x.scholar <> _caller
		union all
		select 3, 'SubmissionDone', author, c.id,
			array[coalesce(c.title, ''), c.venue_title, c.path, c.id::text]
		from closing c, unnest(c.authors) author
		union all
		select 4, 'SubmissionRefunded', f.scholar, f.id,
			array[coalesce(nullif(btrim(f.title), ''), 'a submission'), f.externalid, f.amount::text, f.path]
		from refunds f
	)
	select m.event, count(*)::integer, (array_agg(to_jsonb(m.args) order by m.submission, m.scholar))[1]
	from mail m
	join public.scholars sc on sc.id = m.scholar
	where sc.email is not null and public.notification_allowed(sc.id, m.event)
	group by m.event, m.n
	order by m.n;
end;
$$;

alter function public.bulk_emails (uuid, uuid[], text) OWNER to "postgres";

revoke
execute on function public.bulk_emails (uuid, uuid[], text)
from
	public,
	anon,
	service_role;

grant
execute on function public.bulk_emails (uuid, uuid[], text) to authenticated;

-- close_submissions: close many submissions out at once.
--
-- Every approved, uncompleted non-editor seat is removed unpaid, as the per-submission
-- close-out does for a seat its editor says was not done. With _pay_editors, the editor
-- seats are then paid exactly as mark_submission_done pays them (public._finish_submission);
-- without it, they are removed too and nobody is paid -- for papers decided elsewhere, or
-- that never belonged here. Unapproved offers and claims are left alone: a claim can still be
-- approved after a submission is done.
--
-- The reserve is checked once for the whole batch, so a shortfall proposes one mint, closes
-- nothing, and returns 'insufficient'. _mint_purpose_template takes {amount}, {count} and
-- {shortfall}.
--
-- Own verdicts:
--   done      already done
--   unpriced  paying editors, and an editor seat has no compensation configured
--   closed    closed; the row also carries `payouts` and `removed`, so the caller can tell
--             each person, as close_submission's caller does
create or replace function public.close_submissions (
	_venue uuid,
	_submissions uuid[],
	_pay_editors boolean,
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_v public.venues;
	_id uuid;
	_s public.submissions;
	_verdict text;
	_closing uuid[] := array[]::uuid[];
	_rows jsonb := '[]'::jsonb;
	_total integer := 0;
	_available integer;
	_shortfall integer;
	_mint uuid;
	_seat record;
	_removed jsonb;
	_done jsonb;
	_emailed jsonb;
begin
	select * into _v from public.venues where id = _venue;
	if not found then
		raise exception 'Venue not found';
	end if;
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		-- Locked, so a close-out on the same paper in another session cannot interleave.
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _pay_editors and exists (
			select 1
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _s.id and a.approved and not a.completed and r.priority = 0
				and public._assignment_pay(a.id) is null
		) then
			_verdict := 'unpriced';
		else
			_verdict := null;
			_closing := _closing || _s.id;
		end if;

		if _verdict is not null then
			_rows := _rows || jsonb_build_object(
				'submission', _id,
				'externalid', case when _verdict <> 'missing' then _s.externalid end,
				'verdict', _verdict
			);
		end if;
	end loop;

	if _pay_editors and cardinality(_closing) > 0 then
		select coalesce(sum(public._assignment_pay(a.id)), 0) into _total
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = any(_closing) and a.approved and not a.completed and r.priority = 0;

		select count(*) into _available from public.tokens
			where venue = _venue and currency = _v.currency;

		if _available < _total then
			_shortfall := _total - _available;
			insert into public.transactions (
				creator, from_scholar, from_venue, to_scholar, to_venue,
				tokens, currency, purpose, status
			) values (
				_caller, null, null, null, _venue,
				array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
				_v.currency,
				replace(
					replace(
						replace(_mint_purpose_template, '{amount}', _total::text),
						'{count}', cardinality(_closing)::text
					),
					'{shortfall}', _shortfall::text
				),
				'proposed'
			) returning id into _mint;

			return jsonb_build_object(
				'status', 'insufficient',
				'shortfall', _shortfall,
				'total_amount', _total,
				'mint_transaction_id', _mint,
				'venue_id', _venue,
				'venue_title', _v.title,
				'currency_id', _v.currency,
				'rows', _rows
			);
		end if;
	end if;

	foreach _id in array _closing
	loop
		_removed := '[]'::jsonb;
		for _seat in
			select a.id, a.scholar, r.name as role_name
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _id and a.approved and not a.completed
				and (r.priority > 0 or not _pay_editors)
			order by a.id
		loop
			delete from public.assignments where id = _seat.id;
			_removed := _removed || jsonb_build_object(
				'scholar_id', _seat.scholar,
				'role_name', _seat.role_name
			);
		end loop;

		_done := public._finish_submission(
			_id, _caller, _payment_purpose_template, _mint_purpose_template
		);
		if _done->>'status' <> 'completed' then
			raise exception 'Insufficient tokens to compensate these submissions'' editors'
				using errcode = 'RR003';
		end if;

		-- Told here rather than by the caller, who runs the venue but may have no part in the
		-- paper, which send_venue_email asks for. Null messages mean the caller tells them
		-- itself, as it did before #328.
		_emailed := '[]'::jsonb;
		if _messages is not null then
			_emailed := public._tell_closed(_id, _done->'payouts', _removed, _messages, _caller);
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', (select externalid from public.submissions where id = _id),
			'verdict', 'closed',
			'payouts', coalesce(_done->'payouts', '[]'::jsonb),
			'removed', _removed,
			'emailed', _emailed
		);
	end loop;

	return jsonb_build_object(
		'status', 'completed',
		'venue_id', _venue,
		'currency_id', _v.currency,
		'rows', _rows
	);
end;
$$;

alter function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb) OWNER to "postgres";

revoke
execute on function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb)
from
	public,
	anon;

grant
execute on function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb) to authenticated;

revoke
execute on function public.close_submissions (uuid, uuid[], boolean, text, text, jsonb)
from
	service_role;

-- venue_email_wording: the venue's own wording of each email, for whoever sends any about the
-- venue rather than about one paper: its admins, its editors, and those who staff a role. As
-- paper_email_wording is for a paper's.
create or replace function public.venue_email_wording (_venue uuid) returns table (template text, subject text, body text) language sql security definer stable
set
	search_path='' as $$
	select w.template, w.subject, w.body
	from public.venue_email_templates w
	where w.venueid = _venue and (
		public.isSteward()
		or public.isAdmin(_venue)
		or exists (select from public.roles r where r.venueid = _venue and public.can_staff_role(r.id))
	);
$$;

alter function public.venue_email_wording (uuid) OWNER to "postgres";

revoke
execute on function public.venue_email_wording (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.venue_email_wording (uuid) to authenticated;

-- _notice_venue: the venue of an email about a venue rather than about one paper, if the caller
-- may send it to all of these people, and otherwise null (#328). `_about` is the role, for one
-- about a role; the transaction, for one about a transaction; and otherwise the venue.
--
-- With `_sent`, what the email says must also be true by now, since it follows the action. Without
-- it, the action hasn't happened yet, so only the caller is checked.
create or replace function public._notice_venue (
	_event text,
	_about uuid,
	_scholars uuid[],
	_sent boolean
) returns uuid language plpgsql security definer stable
set
	search_path='' as $$
declare
	_me uuid := (select auth.uid());
	_role public.roles;
	_venue public.venues;
	_t public.transactions;
	_may boolean;
	_true boolean;
	_to uuid[];
begin
	if _event in ('RoleInvite', 'RoleEnrolled', 'RoleRemoved', 'RoleDeleted', 'RolePriorityChanged') then
		select * into _role from public.roles where id = _about;
		select * into _venue from public.venues where id = _role.venueid;
		_may := case
			when _event in ('RoleInvite', 'RoleEnrolled') then public.can_staff_role(_role.id)
			when _event = 'RoleRemoved' then public.isAdmin(_venue.id) or public.isPriorityZero(_venue.id)
			else public.isAdmin(_venue.id)
		end;
		-- The others are sent by the function that makes the change.
		_true := _event = 'RoleInvite' or (_event = 'RolePriorityChanged' and _role.priority = 0);
		_to := array(
			select v.scholarid from public.volunteers v
			where v.roleid = _role.id
				and v.accepted = case when _event = 'RoleInvite' then 'invited' else 'accepted' end::public.invited
		);
	elsif _event in ('TransactionApproved', 'TransactionDeclinedVenue') then
		select * into _t from public.transactions where id = _about;
		select * into _venue from public.venues where id = coalesce(_t.from_venue, _t.to_venue);
		_may := public.isAdmin(_venue.id) and (_t.submission is null or not public.is_recused(_t.submission));
		_true := _t.status = case when _event = 'TransactionApproved' then 'approved' else 'declined' end::public.transaction_status;
		_to := array[_t.creator];
	else
		select * into _venue from public.venues where id = _about;
		if _event in ('SubmissionsAssigned', 'SubmissionsAssignedEditor') then
			_may := exists (select from public.roles r where r.venueid = _venue.id and public.can_staff_role(r.id));
			_true := true;
			-- Only through papers the caller has no conflict with, so that asking doesn't say who
			-- is on one they do.
			_to := array(
				select a.scholar from public.assignments a
				where a.venue = _venue.id and a.scholar = any(_scholars) and a.approved
					and public.can_staff_role(a.role) and not public.is_recused(a.submission)
			);
		elsif _event = 'SubmissionsNeedEditors' then
			_may := public.isAdmin(_venue.id) or public.isPriorityZero(_venue.id);
			_true := true;
		elsif _event in (
			'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueReactivated', 'VenueAddressChanged'
		) then
			_may := public.isAdmin(_venue.id) or public.isSteward();
			_true := case _event
				when 'VenueDeactivated' then _venue.inactive is not null
				when 'VenueReactivated' then _venue.inactive is null
				when 'VenueAddressChanged' then _venue.slug is not null
				else false
			end;
		else
			raise exception 'The email % cannot be sent this way', _event using errcode = '22023';
		end if;
		if _to is null then
			_to := _venue.admins || array(
				select v.scholarid from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _venue.id and r.priority = 0 and v.active and v.accepted = 'accepted'
			);
		end if;
	end if;
	if _me is null or _may is not true then
		return null;
	end if;
	if _sent and (
		_true is not true or coalesce(cardinality(_scholars), 0) = 0 or not (_scholars <@ _to)
	) then
		return null;
	end if;
	return _venue.id;
end;
$$;

alter function public._notice_venue (text, uuid, uuid[], boolean) OWNER to "postgres";

revoke
execute on function public._notice_venue (text, uuid, uuid[], boolean)
from
	public,
	anon,
	authenticated,
	service_role;

-- send_venue_notice: email people about a role, a transaction or the venue itself, in words
-- written for this once (#328). As send_venue_email is for a paper: it asks who is calling and
-- whom they write to, which public.queue_email doesn't, and then queues through it.
create or replace function public.send_venue_notice (
	_event text,
	_args text[],
	_scholars uuid[],
	_about uuid,
	_messages jsonb
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_venue uuid := public._notice_venue(_event, _about, _scholars, true);
	_sent jsonb;
begin
	if _venue is null then
		raise exception 'You cannot email these people about this' using errcode = '42501';
	end if;
	perform public._use_messages(
		_messages, array(select t.template from public.email_templates t where t.event = _event), (select auth.uid())
	);
	_sent := public.queue_email(_event, _args, _scholars, null, _venue, null);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.send_venue_notice (text, text[], uuid[], uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.send_venue_notice (text, text[], uuid[], uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_venue_notice (text, text[], uuid[], uuid, jsonb) to authenticated;

-- set_venue_admins: replace a venue's admins, and tell whoever that adds or removes.
--
-- Here rather than an update the app follows with an email, because someone who removes
-- themselves is no longer an admin when the email would be sent.
create or replace function public.set_venue_admins (
	_venue uuid,
	_admins uuid[],
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_me uuid := (select auth.uid());
	_v public.venues;
	_next uuid[];
	_added jsonb;
	_removed jsonb;
begin
	select * into _v from public.venues where id = _venue for update;
	if _me is null or not found or not (_me = any(_v.admins) or public.isSteward()) then
		raise exception 'Only an admin of the venue can change its admins' using errcode = '42501';
	end if;
	-- Each once, in the order given: the first is who replies go to.
	_next := array(
		select x from unnest(_admins) with ordinality as a (x, n) group by x order by min(n)
	);
	update public.venues set admins = _next where id = _venue;

	perform public._use_messages(_messages, array['VenueAdminAdded', 'VenueAdminRemoved'], _me);
	_added := public.queue_email(
		'VenueAdminAdded', array[_v.title, coalesce(_v.slug, _v.id::text)],
		array(select unnest(_next) except select unnest(_v.admins)), null, _venue, null
	);
	_removed := public.queue_email(
		'VenueAdminRemoved', array[_v.title],
		array(select unnest(_v.admins) except select unnest(_next)), null, _venue, null
	);
	perform public._use_messages(null, '{}', null);
	return jsonb_build_object('added', _added, 'removed', _removed);
end;
$$;

alter function public.set_venue_admins (uuid, uuid[], jsonb) OWNER to "postgres";

revoke
execute on function public.set_venue_admins (uuid, uuid[], jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_admins (uuid, uuid[], jsonb) to authenticated;

-- delete_role: delete a role, and tell everyone who held it. Their volunteer records go with it,
-- so afterward nothing says who they were.
create or replace function public.delete_role (_role uuid, _messages jsonb default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.roles;
	_v public.venues;
	_held uuid[];
	_sent jsonb;
begin
	select * into _r from public.roles where id = _role for update;
	if not found or not public.isAdmin(_r.venueid) then
		raise exception 'Only an admin of the venue can delete its roles' using errcode = '42501';
	end if;
	select * into _v from public.venues where id = _r.venueid;
	_held := array(
		select distinct v.scholarid from public.volunteers v where v.roleid = _role and v.accepted = 'accepted'
	);
	delete from public.roles where id = _role;

	perform public._use_messages(_messages, array['RoleDeleted'], (select auth.uid()));
	_sent := public.queue_email(
		'RoleDeleted', array[_r.name, _v.title, coalesce(_v.slug, _v.id::text)], _held, null, _v.id, null
	);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.delete_role (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.delete_role (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.delete_role (uuid, jsonb) to authenticated;

-- email_reaches: whether an email would reach anyone, so that whoever is about to send it isn't
-- shown one that won't go. People without a verified address get none, nor do those who silenced
-- it. It says only whether, not who or why, and only to those who could send it.
--
-- `_about` is the thank-you note, for those; the charge, for a reminder of one; what _notice_venue
-- takes, for an email about a role, a transaction or the venue; and otherwise the submission, with `_scholars` the people it would go to.
create or replace function public.email_reaches (
	_event text,
	_about uuid,
	_scholars uuid[] default null
) returns boolean language plpgsql security definer stable
set
	search_path='' as $$
declare
	_allowed boolean;
	_to uuid[] := _scholars;
begin
	if _event in ('ThanksReceived', 'ThanksShared', 'ThanksDeclined') then
		select
			public.isAdmin(t.venue) or public.isPriorityZero(t.venue),
			case when _event = 'ThanksReceived' then array(
				select a.scholar from public.assignments a
				where a.submission = t.submission and a.approved and a.scholar <> t.author
			) else array[t.author] end
		into _allowed, _to
		from public.thanks t where t.id = _about;
	elsif _event = 'SubmissionChargeNudge' then
		select public.isAdmin(t.to_venue), array[t.from_scholar] into _allowed, _to
		from public.transactions t where t.id = _about;
	elsif _event in (
		'AssignmentApproved', 'AssignmentRemoved', 'OfferDeclined', 'ClaimDeclined', 'WorkCompensated',
		'AssignmentClosedUnpaid', 'SubmissionDone', 'SubmissionRefunded'
	) then
		select public._edits_submission(_about) or exists (
			select from public.roles r where r.venueid = s.venue and public.can_approve_assignment(_about, r.id)
		) into _allowed
		from public.submissions s where s.id = _about;
	else
		_allowed := public._notice_venue(_event, _about, _scholars, false) is not null;
	end if;
	if _allowed is not true then
		raise exception 'You cannot send this email' using errcode = '42501';
	end if;
	return exists (
		select from public.scholars s
		where s.id = any(_to) and s.email is not null and public.notification_allowed(s.id, _event)
	);
end;
$$;
