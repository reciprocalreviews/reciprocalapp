-- Expertise, asked for where it matters (see DESIGN.md, Volunteering).
--
-- * Offering to review a submission now requires saying what one can evaluate in it. The
--   answer lives in offer_expertise, readable only by the volunteer and the submission's
--   approvers, and is written with the offer by place_offer; the assignments INSERT policy
--   stops admitting a volunteer's own offer so none can arrive without it.
-- * Joining a role, or accepting an invitation to one, requires an expertise answer and
--   the most assignments the scholar will take at a time (create_volunteer and
--   accept_role_invite gain trailing parameters; staff seating someone else are exempt).
-- * Venues may reword both expertise questions.
-- * Profiles gain topics and methods, asked for on the profile and in the reminder.

alter table public.scholars
add column topics text default ''::text not null constraint scholars_topics_check check (char_length(topics)<=1000),
add column methods text default ''::text not null constraint scholars_methods_check check (char_length(methods)<=1000);

grant
update (topics, methods) on public.scholars to authenticated;

alter table public.venues
add column role_expertise_prompt text default null constraint venues_role_expertise_prompt_check check (
	role_expertise_prompt is null
	or char_length(btrim(role_expertise_prompt)) between 1 and 300
),
add column offer_expertise_prompt text default null constraint venues_offer_expertise_prompt_check check (
	offer_expertise_prompt is null
	or char_length(btrim(offer_expertise_prompt)) between 1 and 300
);

-- Offer expertise: what a volunteer says they can evaluate in one submission.
--
-- An offer to review used to be a single click, so an approver deciding between volunteers
-- learned nothing about why any of them fit the paper. Offering now asks the venue's
-- question ("What topical and/or methods expertise do you believe you can evaluate for this
-- submission?" unless the venue rewords it, venues.offer_expertise_prompt) and requires an
-- answer.
--
-- A table of its own rather than a column on assignments: in open review a submission's
-- authors can read its approved assignment rows, and what a volunteer told the approvers
-- about themselves is between them. This table is readable only by the volunteer and by
-- whoever may approve the assignment, and is written only by public.place_offer, so an
-- offer and its answer always arrive together. Withdrawing an offer deletes its assignment,
-- which takes the answer with it.
create table if not exists public.offer_expertise (
	-- The offer this answers: an assignment placed with offer = true.
	assignment uuid not null,
	-- The volunteer's answer, in their own words.
	expertise text not null constraint offer_expertise_expertise_check check (
		char_length(btrim(expertise)) between 1 and 1000
	),
	-- When the offer was made.
	created_at timestamp with time zone default now() not null
);

alter table public.offer_expertise OWNER to "postgres";

alter table only public.offer_expertise
add constraint "offer_expertise_pkey" primary key ("assignment");

alter table only public.offer_expertise
add constraint "offer_expertise_assignment_fkey" foreign KEY ("assignment") references public.assignments ("id") on delete cascade;

alter table public.offer_expertise ENABLE row LEVEL SECURITY;

revoke all on table public.offer_expertise
from
	anon,
	authenticated;

grant
select
	on table public.offer_expertise to authenticated;

grant all on table public.offer_expertise to "service_role";

-- The volunteer who made the offer, and whoever may answer it. The subquery reads
-- assignments under its own policy, which already shows a row to both of them.
create policy "volunteers and approvers can read offer expertise" on public.offer_expertise for
select
	to authenticated using (
		exists (
			select
				1
			from
				public.assignments a
			where
				a.id=offer_expertise.assignment
				and (
					a.scholar=(
						select
							auth.uid ()
					)
					or public.can_approve_assignment (a.submission, a.role)
				)
		)
	);

-- place_offer: a volunteer offers to review a submission in a role, saying what they can
-- evaluate in it. The only way an offer is made: the assignments INSERT policy no longer
-- admits a volunteer's own offer, so none can arrive without its answer.
--
-- SECURITY DEFINER, so it re-implements what that policy branch checked: the caller is an
-- accepted, active volunteer in the role, at the submission's venue, and the submission is
-- open to volunteers. Everything else about placing an offer -- the role takes offers, the
-- submission is under review, the venue is active, no duplicate, the role is not full, the
-- volunteer is within their offer limit -- is public.enforce_offer_rules, which still fires
-- on the insert below and still sees the caller through auth.uid().
create or replace function public.place_offer (
	_submission uuid,
	_role uuid,
	_expertise text,
	_preference uuid default null
) returns uuid language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_venue uuid;
	_id uuid;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	if coalesce(btrim(_expertise), '') = '' then
		raise exception 'Say what you can evaluate in this submission' using errcode = 'RR031';
	end if;

	select s.venue into _venue from public.submissions s where s.id = _submission;
	if _venue is null then
		raise exception 'Submission not found';
	end if;

	if not exists (
		select 1
		from public.volunteers v
		join public.roles r on r.id = v.roleid
		where v.roleid = _role and r.venueid = _venue and v.scholarid = _caller
			and v.active and v.accepted = 'accepted'
	) then
		raise exception 'You do not volunteer in this role' using errcode = '42501';
	end if;

	if public.submission_offers_closed(_submission) then
		raise exception 'This submission is not open to volunteers' using errcode = 'RR026';
	end if;

	if _preference is not null and not exists (
		select 1 from public.preference_levels p where p.id = _preference and p.venueid = _venue
	) then
		raise exception 'That preference level does not belong to this venue';
	end if;

	insert into public.assignments (venue, submission, scholar, role, offer, approved, preferenceid)
	values (_venue, _submission, _caller, _role, true, false, _preference)
	returning id into _id;

	insert into public.offer_expertise (assignment, expertise)
	values (_id, btrim(_expertise));

	return _id;
end;
$$;

alter function public.place_offer (uuid, uuid, text, uuid) OWNER to "postgres";

revoke
execute on function public.place_offer (uuid, uuid, text, uuid)
from
	public,
	anon;

grant
execute on function public.place_offer (uuid, uuid, text, uuid) to authenticated;

drop policy "admins, approvers and volunteers can create assignments" on public.assignments;

create policy "admins, approvers and volunteers can create assignments" on "public"."assignments" for insert to "authenticated"
with
	check (
		(
			-- Whoever may approve an assignment for this role on this submission may
			-- create one. Covers venue admins and the submission's editor.
			--
			-- The old rule paired a venue-wide approver check with isAssigned, which
			-- asks only for an approved assignment in SOME role on the submission --
			-- so a scholar seated as a plain reviewer, who also volunteered in the
			-- approving role venue-wide, could seat further reviewers alongside
			-- themselves. The approver seated here may still seat anyone in the roles
			-- they approve, including themselves.
			public.can_approve_assignment (submission, role)
			-- A volunteer's own offer is not written here: it goes through public.place_offer,
			-- which records the expertise they say they can bring to the paper in the same
			-- transaction, so an offer cannot arrive without it (supabase/schemas/offer_expertise.sql).
			-- An editor of the venue claiming a submission nobody is editing yet. See
			-- public.can_claim_editor_role above for why this branch has to exist and
			-- why it is drawn this narrowly; the checks here are the ones the function
			-- cannot make for itself, since it is not told who is being seated.
			or (
				scholar=(
					select
						auth.uid () as "uid"
				)
				and not offer
				and not completed
				and public.can_claim_editor_role (submission, role)
			)
		)
	);

drop function public.create_volunteer (uuid, uuid, boolean, boolean, integer);

create or replace function public.create_volunteer (
	_scholarid uuid,
	_roleid uuid,
	_accepted boolean,
	_compensate boolean,
	_papers integer,
	_expertise text default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_venueid uuid;
	_invited boolean;
	_existing_count integer;
	_volunteer_id uuid;
	_granted integer := 0;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- Look up the role's venue and whether it is invite-only.
	select venueid, invited into _venueid, _invited from public.roles where id = _roleid;
	if _venueid is null then
		raise exception 'Role not found';
	end if;

	-- Whoever staffs the role (see can_staff_role) may add anyone; otherwise a scholar may
	-- only add themselves, and only to a role that is not invite-only.
	if not (public.can_staff_role(_roleid) or (_caller = _scholarid and not _invited)) then
		raise exception 'You are not authorized to volunteer for this role';
	end if;

	-- A scholar joining a role themselves says what they can evaluate in it and how many
	-- assignments they will take at a time. Without both, editors choosing reviewers know
	-- only a name, and the prompts that used to follow joining were left blank by most.
	-- Whoever seats or invites someone else cannot answer for them; those volunteers are
	-- asked on the venue page instead. RR031.
	if _caller = _scholarid and _accepted
		and (coalesce(btrim(_expertise), '') = '' or coalesce(_papers, 0) < 1) then
		raise exception 'Say what you can evaluate and how many assignments you will take at a time'
			using errcode = 'RR031';
	end if;

	-- No duplicate volunteering for the same role. RR004 surfaces the specific
	-- "already volunteered" message.
	if exists (select 1 from public.volunteers where scholarid = _scholarid and roleid = _roleid) then
		raise exception 'Already volunteered for this role' using errcode = 'RR004';
	end if;

	-- Welcome tokens are standing policy of one venue, so they are granted once
	-- per scholar per venue: someone who volunteered elsewhere is still a
	-- newcomer here, and this venue's currency is not one they already hold.
	-- Count only their existing volunteer rows at this venue, before inserting
	-- the new one.
	select count(*) into _existing_count
	from public.volunteers v
	join public.roles r on r.id = v.roleid
	where v.scholarid = _scholarid and r.venueid = _venueid;

	-- Create the volunteer record.
	insert into public.volunteers (scholarid, roleid, active, accepted, expertise, papers)
	values (
		_scholarid, _roleid, _accepted,
		case when _accepted then 'accepted'::public.invited else 'invited'::public.invited end,
		coalesce(btrim(_expertise), ''), _papers
	) returning id into _volunteer_id;

	-- First role at this venue and compensation requested? Settle the welcome
	-- grant in the same transaction, so the volunteer can never exist without it.
	if _existing_count = 0 and _compensate then
		_granted := public._welcome_volunteer(_caller, _scholarid, _roleid, 'Welcome tokens for volunteering');
	end if;

	-- Tell the venue's top-priority role holders -- but only when a scholar volunteered for
	-- THEMSELVES for an OPEN role. That is the news: an admin adding someone is not news to
	-- the admins, and an invitation is answered through accept_role_invite, which stays
	-- deliberately silent because the people who would be told are the ones who sent it.
	--
	-- The predicate is the authorization branch above, reused verbatim rather than restated,
	-- so "may this person volunteer here" and "is this worth telling anyone" cannot drift
	-- apart. It deliberately does not also require _accepted: the interface always passes
	-- true on this path (VolunteerStatus.svelte), and a hand-rolled call passing false makes
	-- a self-invitation that accept_role_invite later resolves without a second notice -- a
	-- dead corner worth accepting to keep one predicate instead of two nearly-identical ones.
	--
	-- Best effort, like delivery itself (see send_email): the volunteer record and its
	-- welcome grant are what must not be lost, and no failure to compose a notice may roll
	-- them back.
	begin
		if _caller = _scholarid and not _invited then
			perform public._notify_new_volunteer(_venueid, _roleid, _scholarid);
		elsif _caller <> _scholarid and _accepted then
			-- The other side of that condition, and the case nobody was told about at all.
			--
			-- An administrator can seat somebody directly, with no invitation to accept. The
			-- notice above is deliberately suppressed for it (it is the admin's own action, so
			-- it is not news to the admins), and RoleInvite only fires where there IS an
			-- invitation -- so the person acquiring a venue commitment, and possibly a welcome
			-- grant with it, was the one party who heard nothing.
			--
			-- Consequential: it is a role with obligations, arriving unasked. No preference is
			-- consulted, for the same reason RoleInvite consults none.
			insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
			select
				'RoleEnrolled', s.id, _caller, _venueid, s.email, null, null,
				to_jsonb(array[
					r.name,
					v.title,
					coalesce(v.slug, v.id::text),
					s.id::text
				])
			from public.scholars s, public.roles r, public.venues v
			where s.id = _scholarid
				and r.id = _roleid
				and v.id = _venueid
				and s.email is not null;
		end if;
	exception when others then
		raise warning 'create_volunteer: volunteer % was created but the venue could not be notified: % (%)',
			_volunteer_id, sqlerrm, sqlstate;
	end;

	-- Return the new volunteer id and what the grant actually came to.
	return jsonb_build_object('volunteer_id', _volunteer_id, 'welcome_granted', _granted);
end;
$function$;

revoke
execute on function public.create_volunteer (uuid, uuid, boolean, boolean, integer, text)
from
	public,
	anon;

grant
execute on function public.create_volunteer (uuid, uuid, boolean, boolean, integer, text) to authenticated;

drop function public.accept_role_invite (uuid, public.invited);

create or replace function public.accept_role_invite (
	_volunteer_id uuid,
	_response public.invited,
	_expertise text default null,
	_papers integer default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
	_caller uuid;
	_v public.volunteers;
	_venueid uuid;
	_total integer;
	_granted integer := 0;
begin
	-- Identify and require an authenticated caller.
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	-- Load the invitation; only the invited scholar may respond to it.
	select * into _v from public.volunteers where id = _volunteer_id;
	if not found then
		raise exception 'Volunteer record not found';
	end if;
	if _caller <> _v.scholarid then
		raise exception 'You can only respond to your own invitations';
	end if;

	-- Count the scholar's volunteer rows at this role's venue to detect a
	-- first-role acceptance here; the grant is once per scholar per venue. The
	-- invitation row already exists, so a count of 1 means it is their only one.
	select venueid into _venueid from public.roles where id = _v.roleid;
	select count(*) into _total
	from public.volunteers v
	join public.roles r on r.id = v.roleid
	where v.scholarid = _v.scholarid and r.venueid = _venueid;

	-- Accepting is joining, so it asks what joining asks (see create_volunteer, RR031).
	if _response = 'accepted'
		and (coalesce(btrim(_expertise), '') = '' or coalesce(_papers, 0) < 1) then
		raise exception 'Say what you can evaluate and how many assignments you will take at a time'
			using errcode = 'RR031';
	end if;

	-- Apply the response and (re)activate the record, keeping the answers given on accepting.
	update public.volunteers
	set
		active = true,
		accepted = _response,
		expertise = case when _response = 'accepted' then btrim(_expertise) else expertise end,
		papers = case when _response = 'accepted' then _papers else papers end
	where id = _volunteer_id;

	-- Accepting a first invitation at this venue earns its welcome grant,
	-- recorded atomically.
	if _total = 1 and _v.accepted = 'invited' and _response = 'accepted' then
		_granted := public._welcome_volunteer(_v.scholarid, _v.scholarid, _v.roleid, 'Welcome tokens for accepting role invite');
	end if;

	-- Return the volunteer id that was updated and what the grant came to.
	return jsonb_build_object('volunteer_id', _volunteer_id, 'welcome_granted', _granted);
end;
$function$;

revoke
execute on function public.accept_role_invite (uuid, public.invited, text, integer)
from
	public,
	anon;

grant
execute on function public.accept_role_invite (uuid, public.invited, text, integer) to authenticated;

-- Erasure empties the new free-text fields; the export includes offer answers.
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
			reply_to = case when reply_to = _old_email then null else reply_to end
		where (cc is not null and _old_email = any (cc))
			or reply_to = _old_email;
		get diagnostics _copied = row_count;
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

alter function public.forget_scholar (uuid) OWNER to "postgres";

revoke
execute on function public.forget_scholar (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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

alter function public.export_scholar_data (uuid) OWNER to "postgres";

revoke
execute on function public.export_scholar_data (uuid)
from
	public,
	anon;

grant
execute on function public.export_scholar_data (uuid) to authenticated;
