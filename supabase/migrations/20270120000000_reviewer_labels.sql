-- Lets people who have reviewed a paper read each other's reviews, under labels that stand in for their
-- names (#296).
create type public.reviewer_label_set as enum('numbers', 'letters', 'animals', 'fruits');

alter type public.reviewer_label_set OWNER to "postgres";

alter table public.venues
add column reviewer_label_set public.reviewer_label_set default 'numbers' not null,
add column reviewers_named boolean default false not null,
add column reviews_separate boolean default false not null;

grant
update (reviewer_label_set, reviewers_named, reviews_separate) on public.venues to authenticated;

--------------------------------------
-- Schema
create table if not exists public.reviewer_labels (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	-- Null once they erased their account. Their review keeps its label.
	scholar uuid default null references public.scholars (id) on delete set null,
	-- The words come from the locale, by their place in its list, from 1. Past the end of a list,
	-- they start again with a number: 27 is the first animal's "2".
	label_set public.reviewer_label_set not null,
	item integer not null constraint reviewer_labels_item_check check (item>0),
	constraint reviewer_labels_scholar_unique unique (submission, scholar),
	constraint reviewer_labels_item_unique unique (submission, label_set, item)
);

create index reviewer_labels_scholar_index on public.reviewer_labels using btree (scholar);

--------------------------------------
-- Security
-- No client reads these: a list of them would count a paper's reviewers.
alter table public.reviewer_labels OWNER to postgres;

alter table public.reviewer_labels ENABLE row LEVEL SECURITY;

revoke all on table public.reviewer_labels
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- _label_reviewer: a scholar's label on a paper, drawing one if they have none. Someone who reviewed
-- an earlier or later version keeps theirs. A paper stays with the set its labels already come from,
-- whatever the venue has chosen since.
create or replace function public._label_reviewer (_submission uuid, _scholar uuid) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
	_versions uuid[];
	_set public.reviewer_label_set;
	_item integer;
	_first integer := 1;
	_last integer;
begin
	-- Two people assigned at once can't draw the same label.
	perform pg_advisory_xact_lock(hashtextextended('reviewer_labels:' || _submission::text, 0));
	select l.id into _id from public.reviewer_labels l where l.submission = _submission and l.scholar = _scholar;
	if found then
		return _id;
	end if;

	with recursive versions (id) as (
		select _submission
		union
		select s.id from versions v
		join public.submissions this on this.id = v.id
		join public.submissions s on s.id = this.previous or s.previous = this.id
	)
	select array_agg(v.id) into _versions from versions v;

	select l.label_set, l.item into _set, _item from public.reviewer_labels l
	where l.scholar = _scholar and l.submission = any (_versions)
		-- Only if two papers that each had labels were linked afterward
		and not exists (
			select from public.reviewer_labels taken
			where taken.submission = _submission and taken.label_set = l.label_set and taken.item = l.item
		)
	limit 1;

	if _item is null then
		select coalesce(
			(select l.label_set from public.reviewer_labels l
				where l.submission = any (_versions) order by l.submission = _submission desc limit 1),
			v.reviewer_label_set
		) into _set
		from public.submissions s join public.venues v on v.id = s.venue where s.id = _submission;
		_last := case _set when 'numbers' then 9 else 26 end;
		loop
			select n into _item from generate_series(_first, _last) n
			where not exists (
				select from public.reviewer_labels l
				where l.submission = any (_versions) and l.label_set = _set and l.item = n
			)
			order by random() limit 1;
			exit when found;
			_first := _last + 1;
			_last := case _set when 'numbers' then _last * 10 + 9 else _last + 26 end;
		end loop;
	end if;

	insert into public.reviewer_labels (submission, scholar, label_set, item)
	values (_submission, _scholar, _set, _item)
	returning id into _id;
	return _id;
end;
$$;

alter function public._label_reviewer (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._label_reviewer (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Everyone assigned to write a review gets a label then, before anyone has written anything.
create or replace function public.label_reviewer () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if public._review_form(new.submission, new.role) <> '[]'::jsonb then
		perform public._label_reviewer(new.submission, new.scholar);
	end if;
	return null;
end;
$$;

alter function public.label_reviewer () OWNER to "postgres";

revoke
execute on function public.label_reviewer ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger label_reviewer
after insert or update of approved on public.assignments for each row when (new.approved)
execute function public.label_reviewer ();

--------------------------------------
-- Reviews say how other reviewers will see them
alter table public.reviews
add column label uuid default null references public.reviewer_labels (id) on delete set null,
add column named boolean not null default false,
add column separate boolean not null default false;

create index reviews_label_index on public.reviews using btree (label);

create or replace function public.start_review (_assignment uuid) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
	_form jsonb;
	_id uuid;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public._may_review(_assignment) then
		raise exception 'You cannot review this paper now' using errcode = 'RR088';
	end if;
	select r.id into _id from public.reviews r
	where r.submission = _a.submission and r.role = _a.role and r.scholar = _a.scholar;
	if found then
		update public.reviews set assignment = _assignment where id = _id and assignment is distinct from _assignment;
		return _id;
	end if;
	_form := public._review_form(_a.submission, _a.role);
	if _form = '[]'::jsonb then
		raise exception 'This venue has no review form for that role' using errcode = 'RR089';
	end if;
	insert into public.reviews (submission, assignment, scholar, role, role_name, form, label, named, separate)
	select _a.submission, _a.id, _a.scholar, _a.role, r.name, _form,
		public._label_reviewer(_a.submission, _a.scholar), v.reviewers_named, v.reviews_separate
	from public.roles r join public.venues v on v.id = r.venueid where r.id = _a.role
	returning id into _id;
	return _id;
end;
$$;

drop function public.my_reviews (uuid);

drop function public.paper_reviews (uuid);

create or replace function public.my_reviews (_submission uuid) returns table (
	id uuid,
	assignment uuid,
	role_name text,
	form jsonb,
	draft jsonb,
	revision integer,
	updated_at timestamp with time zone,
	-- When it was last submitted, or null
	submitted_at timestamp with time zone,
	-- Whether it can be submitted, or revised, now
	open boolean,
	-- How it was answered, unless it is waiting for an answer, and what they were told
	outcome public.review_outcome,
	message text,
	paid boolean,
	decided_at timestamp with time zone,
	label_set public.reviewer_label_set,
	label_item integer,
	named boolean,
	separate boolean
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.role_name, r.form, r.draft, r.revision, r.updated_at,
		(select max(v.submitted_at) from public.review_versions v where v.review = r.id),
		r.assignment is not null and public._may_review(r.assignment),
		d.outcome, d.message, d.paid, d.created_at,
		l.label_set, l.item, r.named and venue.reviewers_named, r.separate or venue.reviews_separate
	from public.reviews r
	join public.submissions s on s.id = r.submission
	join public.venues venue on venue.id = s.venue
	left join public.reviewer_labels l on l.id = r.label
	left join lateral public._review_decision(r.id) d on true
	where r.submission = _submission and r.scholar = (select auth.uid())
		and not public._is_recused(_submission, r.scholar)
	order by r.created_at, r.id;
$$;

alter function public.my_reviews (uuid) OWNER to "postgres";

revoke
execute on function public.my_reviews (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.my_reviews (uuid) to authenticated;

create or replace function public._reads_reviews (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.reviews r
		join public.assignments a on a.id = r.assignment and a.approved
		where r.submission = _submission and r.scholar = (select auth.uid())
			and exists (select from public.review_versions v where v.review = r.id)
			and not exists (select from public._review_decision(r.id) d where d.outcome = 'withheld')
	);
$$;

alter function public._reads_reviews (uuid) OWNER to "postgres";

revoke
execute on function public._reads_reviews (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.paper_reviews (_submission uuid) returns table (
	id uuid,
	assignment uuid,
	scholar uuid,
	whole boolean,
	hidden boolean,
	label_set public.reviewer_label_set,
	label_item integer,
	role uuid,
	role_name text,
	version integer,
	submitted_at timestamp with time zone,
	answers jsonb,
	partial boolean,
	outcome public.review_outcome,
	message text,
	paid boolean,
	decided_at timestamp with time zone,
	conflicted boolean
) language sql security definer stable
set
	search_path='' as $$
	select r.id,
		case when w.whole then r.assignment end,
		case when w.whole or w.named then r.scholar end,
		w.whole,
		not (w.whole or w.named),
		l.label_set, l.item, r.role, r.role_name, v.version, v.submitted_at,
		coalesce((
			select jsonb_agg(jsonb_build_object(
				'question', a.question, 'kind', a.kind, 'prompt', a.prompt, 'audience', a.audience, 'answer', a.answer
			) order by a.position)
			from public.review_answers a where a.version = v.id and (w.whole or a.audience <> 'editors')
		), '[]'::jsonb),
		not w.whole and exists (select from public.review_answers a where a.version = v.id and a.audience = 'editors'),
		case when w.whole then d.outcome end,
		case when w.whole then d.message end,
		case when w.whole then d.paid end,
		case when w.whole then d.created_at end,
		w.whole and public._is_recused(_submission, r.scholar)
	from public.reviews r
	join public.submissions s on s.id = r.submission
	join public.venues venue on venue.id = s.venue
	left join public.reviewer_labels l on l.id = r.label
	left join lateral public._review_decision(r.id) d on true
	cross join lateral (
		select * from public.review_versions v where v.review = r.id order by v.version desc limit 1
	) v
	cross join lateral (
		select coalesce(r.scholar = (select auth.uid()), false) or public.can_approve_assignment(_submission, r.role) as whole,
			r.named and venue.reviewers_named as named
	) w
	where r.submission = _submission
		and not public.is_recused(_submission)
		and (w.whole or (
			not r.separate and not venue.reviews_separate
			and coalesce(d.outcome = 'accepted', true)
			and public._reads_reviews(_submission)
		))
	order by (select min(f.submitted_at) from public.review_versions f where f.review = r.id), r.id;
$$;

alter function public.paper_reviews (uuid) OWNER to "postgres";

revoke
execute on function public.paper_reviews (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_reviews (uuid) to authenticated;

-- Labels are part of what is erased and exported.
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
		'review_invitations', (select coalesce(jsonb_agg(to_jsonb(i) - 'inviter' - 'reminder' - 'reminder_writer' - 'reminder_off'), '[]'::jsonb)
			from public.review_invitations i where i.scholar = _target or i.email = lower(_target_email)),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		'review_decisions', (select coalesce(jsonb_agg(to_jsonb(d) - 'decider' order by d.id), '[]'::jsonb)
			from public.review_decisions d where d.decider = _target),
		-- Only their writer may read what they haven't submitted, as with drafts of papers.
		'reviews', (select coalesce(jsonb_agg(
				case when _target = _caller then to_jsonb(r) else to_jsonb(r) - 'draft' end || jsonb_build_object('submitted', (
					select coalesce(jsonb_agg(to_jsonb(v) || jsonb_build_object('answers', (
						select jsonb_agg(to_jsonb(w) - 'version' order by w.position) from public.review_answers w where w.version = v.id
					)) order by v.version), '[]'::jsonb)
					from public.review_versions v where v.review = r.id
				), 'decisions', (
					select coalesce(jsonb_agg(to_jsonb(d) - 'review' - 'decider' order by d.id), '[]'::jsonb)
					from public.review_decisions d where d.review = r.id
				))
			), '[]'::jsonb)
			from public.reviews r where r.scholar = _target
				and (_target = _caller or exists (select from public.review_versions v where v.review = r.id))),
		-- What other reviewers call them.
		'reviewer_labels', (select coalesce(jsonb_agg(to_jsonb(l) - 'id'), '[]'::jsonb)
			from public.reviewer_labels l where l.scholar = _target),
		'extension_requests', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.extension_requests e join public.assignments a on a.id = e.assignment where a.scholar = _target),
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
