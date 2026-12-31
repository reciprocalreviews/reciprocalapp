-- Reminds reviewers before and after their reviews are due, tells editors about late ones, and says which
-- reviews are ready to answer (#296).

create type public.review_reminder_kind as enum('due_soon', 'overdue', 'editors');

alter type public.review_reminder_kind OWNER to "postgres";

-- What is still to be sent, and has been, about when someone's work on a paper is due. A row of each
-- kind is made whenever a due date is set, and changing the date starts them all again.
create table if not exists public.review_reminders (
	assignment uuid not null references public.assignments (id) on delete cascade,
	kind public.review_reminder_kind not null,
	-- When the due date was set, which a reminder can't go halfway to without
	since timestamp with time zone not null default now(),
	sent_at timestamp with time zone default null,
	-- Whether not to send it, and the subject and message to send instead of the venue's if someone
	-- wrote one, and who did. Never for the kind that goes to editors.
	off boolean not null default false,
	message jsonb default null,
	writer uuid default null references public.scholars (id) on delete set null,
	primary key (assignment, kind)
);

create index review_reminders_writer_index on public.review_reminders using btree (writer);

--------------------------------------
-- Security
alter table public.review_reminders OWNER to postgres;

alter table public.review_reminders ENABLE row LEVEL SECURITY;

-- Read and written only through the functions below.
revoke all on table public.review_reminders
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- start_review_reminders: line up the reminders for a new due date. What an editor wrote or turned off
-- is kept, except the wording of one that was already sent.
create or replace function public.start_review_reminders () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if tg_op = 'UPDATE' and old.approved and new.due_at is not distinct from old.due_at then
		return null;
	end if;
	insert into public.review_reminders (assignment, kind)
	select new.id, k
	from unnest(enum_range(null::public.review_reminder_kind)) k
	where exists (select from public.submissions s where s.id = new.submission and s.hosted)
		and exists (select from public.roles r where r.id = new.role and r.priority > 0)
	on conflict (assignment, kind) do update
	set since = now(), sent_at = null,
		message = case when review_reminders.sent_at is null then review_reminders.message end,
		writer = case when review_reminders.sent_at is null then review_reminders.writer end;
	return null;
end;
$$;

alter function public.start_review_reminders () OWNER to "postgres";

revoke
execute on function public.start_review_reminders ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger start_review_reminders
after insert or update of approved,
due_at on public.assignments for each row when (
	new.approved
	and new.due_at is not null
)
execute function public.start_review_reminders ();

-- _review_remind_at: when a reminder goes out: three days before the review is due, or halfway there
-- if they had less than six; and a day after, for the one to whoever is late and the one to editors.
create or replace function public._review_remind_at (
	_kind public.review_reminder_kind,
	_since timestamp with time zone,
	_due_at timestamp with time zone
) returns timestamp with time zone language sql stable
set
	search_path='' as $$
	select case _kind
		when 'due_soon' then _due_at - least(interval '3 days', (_due_at - _since) / 2)
		else _due_at + interval '1 day'
	end;
$$;

alter function public._review_remind_at (
	public.review_reminder_kind,
	timestamp with time zone,
	timestamp with time zone
) OWNER to "postgres";

revoke
execute on function public._review_remind_at (
	public.review_reminder_kind,
	timestamp with time zone,
	timestamp with time zone
)
from
	public,
	anon,
	authenticated,
	service_role;

-- _review_outstanding: whether someone has a review to submit here: one never submitted, or one sent
-- back to be improved. Roles without a review form are left alone, because we can't tell whether their
-- work is done.
create or replace function public._review_outstanding (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select public._reviewing_seat(_assignment) and exists (
		select from public.assignments a
		where a.id = _assignment and a.compensation_requested_at is null
			and not public._is_recused(a.submission, a.scholar)
			and (
				public._review_form(a.submission, a.role) <> '[]'::jsonb
				or exists (select from public.reviews r where r.assignment = a.id)
			)
	);
$$;

alter function public._review_outstanding (uuid) OWNER to "postgres";

revoke
execute on function public._review_outstanding (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Send what is due, once each, unless it was turned off. Nothing goes out while a request for more time
-- is waiting for an answer. Editors get one email for all the reviews of a paper that become late
-- together. Run hourly by the `remind-reviewers` cron job.
create or replace function private.remind_reviewers () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_r record;
	_event text;
	_late uuid[] := '{}';
begin
	for _r in
		select m.*
		from public.review_reminders m
		join public.assignments a on a.id = m.assignment
		where m.sent_at is null and not m.off
			and now() >= public._review_remind_at(m.kind, m.since, a.due_at)
			and (m.kind <> 'due_soon' or a.due_at > now())
			and (m.kind = 'editors' or exists (
				select from public.scholars s where s.id = a.scholar and s.email is not null
			))
			and not exists (
				select from public.extension_requests e where e.assignment = a.id and e.status = 'open'
			)
			and public._review_outstanding(a.id)
		order by a.due_at, m.assignment, m.kind
		for update of m skip locked
	loop
		if _r.kind = 'editors' then
			_late := _late || _r.assignment;
		else
			_event := case _r.kind when 'due_soon' then 'ReviewDueSoon' else 'ReviewOverdue' end;
			perform public._use_messages(jsonb_build_object(_event, _r.message), array[_event], _r.writer);
			perform public._tell_due_date(_r.assignment, _event);
		end if;
		update public.review_reminders set sent_at = now() where assignment = _r.assignment and kind = _r.kind;
	end loop;
	perform public._use_messages(null, '{}', null);
	perform public._tell_inviter(l.submission, l.role, l.inviter, 'ReviewOverdueToEditors')
	from (
		select distinct a.submission, a.role, (
			select i.inviter from public.review_invitations i
			where i.submission = a.submission and i.role = a.role and i.scholar = a.scholar and i.status = 'accepted'
			order by i.created_at desc limit 1
		) as inviter
		from public.assignments a
		where a.id = any (_late)
	) l;
end;
$$;

alter function private.remind_reviewers () OWNER to "postgres";

revoke
execute on function private.remind_reviewers ()
from
	public,
	anon,
	authenticated,
	service_role;

-- paper_reminders: what each person with a review to submit has been sent, and will be, for whoever
-- assigns their role. `remind_at` is null once it is sent or too late to be. It says nothing
-- about whether a review was started.
create or replace function public.paper_reminders (_submission uuid) returns table (
	assignment uuid,
	kind public.review_reminder_kind,
	remind_at timestamp with time zone,
	sent_at timestamp with time zone,
	off boolean,
	message jsonb
) language sql security definer stable
set
	search_path='' as $$
	select m.assignment, m.kind,
		case when m.sent_at is null and (m.kind <> 'due_soon' or a.due_at > now())
			then public._review_remind_at(m.kind, m.since, a.due_at) end,
		m.sent_at, m.off, m.message
	from public.review_reminders m
	join public.assignments a on a.id = m.assignment
	where a.submission = _submission and m.kind <> 'editors'
		and public.can_approve_assignment(_submission, a.role)
		and public._review_outstanding(a.id)
	order by m.assignment, m.kind;
$$;

alter function public.paper_reminders (uuid) OWNER to "postgres";

revoke
execute on function public.paper_reminders (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_reminders (uuid) to authenticated;

-- set_review_reminder: what to remind a reviewer with, null for the venue's usual reminder, and whether
-- to at all. For whoever could change their due date, until it is sent.
create or replace function public.set_review_reminder (
	_assignment uuid,
	_kind public.review_reminder_kind,
	_send boolean,
	_message jsonb
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment;
	if not found or _kind is null or _kind = 'editors' or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot change this reminder' using errcode = '42501';
	end if;
	update public.review_reminders
	set off = not coalesce(_send, true), message = public._checked_message(_message),
		writer = case when public._checked_message(_message) is not null then (select auth.uid()) end
	where assignment = _assignment and kind = _kind and sent_at is null
		and (_kind <> 'due_soon' or _a.due_at > now())
		and public._review_outstanding(_assignment);
	if not found then
		raise exception 'There is no reminder left to change' using errcode = 'RR084';
	end if;
end;
$$;

alter function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb) to authenticated;

-- Work already due here is reminded of too.
insert into public.review_reminders (assignment, kind, since)
select a.id, k, a.created_at
from public.assignments a
join public.submissions s on s.id = a.submission and s.hosted
join public.roles r on r.id = a.role and r.priority > 0
cross join unnest(enum_range(null::public.review_reminder_kind)) k
where a.approved and not a.completed and a.due_at is not null;

-- Counts the reviews that are ready to answer.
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
		select h.id, h.title, h.venue, h.created_at, 'to_answer', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is not null and public._awaits_answer(a.id)
		)::integer
		from handled h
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
		array_position(array['check', 'returned', 'to_answer', 'more_time', 'unanswered', 'past_due', 'too_few'], n.need);
$$;

-- Reminders someone wrote are part of what is erased.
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

	-- A review they never submitted, which nobody else has read, goes. One they did is part of how the
	-- paper was decided, so it stays without their name, and without what they changed since.
	delete from public.reviews r
	where r.scholar = _scholar and not exists (select from public.review_versions v where v.review = r.id);
	update public.reviews set scholar = null, draft = '{}'::jsonb where scholar = _scholar;
	-- Other reviewers still know them by the label.
	update public.reviewer_labels set scholar = null where scholar = _scholar;
	-- What they decided about others' reviews stays, unsigned, as their letters do.
	update public.review_decisions set decider = null where decider = _scholar;

	-- What editors wrote to remind them, and that they wrote to remind others.
	update public.review_reminders set writer = null where writer = _scholar;
	update public.review_reminders m set message = null, writer = null from public.assignments a
	where a.id = m.assignment and a.scholar = _scholar and m.message is not null;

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

-- Three new emails that venues can word.
insert into public.email_templates (event, template) values
	('AccessibleVersionAdded', 'AccessibleVersionAdded'),
	('AccessibleVersionRequested', 'AccessibleVersionRequested'),
	('AssignmentApproved', 'AssignmentApproved'),
	('AssignmentClosedUnpaid', 'AssignmentClosedUnpaid'),
	('AssignmentRemoved', 'AssignmentRemoved'),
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
	('CallForVolunteers', 'CallForVolunteers'),
	('ClaimDeclined', 'ClaimDeclined'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationPending'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteDeclined'),
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('OfferDeclined', 'OfferDeclined'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
	('ReviewDueSoon', 'ReviewDueSoon'),
	('ReviewerConflicted', 'ReviewerConflicted'),
	('ReviewInvitationAccepted', 'ReviewInvitationAccepted'),
	('ReviewInvitationCancelled', 'ReviewInvitationCancelled'),
	('ReviewInvitationDeclined', 'ReviewInvitationDeclined'),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewOverdue', 'ReviewOverdue'),
	('ReviewOverdueToEditors', 'ReviewOverdueToEditors'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('ReviewReturned', 'ReviewReturned'),
	('ReviewRevised', 'ReviewRevised'),
	('ReviewSubmitted', 'ReviewSubmitted'),
	('ReviewWithheld', 'ReviewWithheld'),
	('RoleDeleted', 'RoleDeleted'),
	('RoleEnrolled', 'RoleEnrolled'),
	('RoleInvite', 'RoleInvite'),
	('RolePriorityChanged', 'RolePriorityChanged'),
	('RoleRemoved', 'RoleRemoved'),
	('SubmissionAssignedEditor', 'SubmissionAssignedEditor'),
	('SubmissionCharged', 'SubmissionCharged'),
	('SubmissionChargeNudge', 'SubmissionChargeNudge'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionEditorConflicted'),
	('SubmissionHandedOff', 'SubmissionHandedOff'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionNeedsEditor'),
	('SubmissionRefunded', 'SubmissionRefunded'),
	('SubmissionsAssigned', 'SubmissionsAssigned'),
	('SubmissionsAssignedEditor', 'SubmissionsAssignedEditor'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('ThanksDeclined', 'ThanksDeclined'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionDeclinedVenue', 'TransactionDeclinedVenue'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueAddressChanged', 'VenueAddressChanged'),
	('VenueAdminAdded', 'VenueAdminAdded'),
	('VenueAdminRemoved', 'VenueAdminRemoved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueOutOfTokens', 'VenueOutOfTokens'),
	('VenueReactivated', 'VenueReactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerResumed'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment'),
	('WorkCompensated', 'WorkCompensated')
on conflict (event) do update set template = excluded.template;

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');

select
	cron.schedule (
		'remind-reviewers',
		'46 * * * *',
		$$select private.remind_reviewers()$$
	);
