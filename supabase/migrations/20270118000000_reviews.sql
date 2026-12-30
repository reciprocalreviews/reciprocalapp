-- Lets people write and submit reviews of papers reviewed here, and editors read them (#296).

--------------------------------------
-- Schema
--
-- Reviews of papers reviewed here (#59, #296). Nobody reads or writes these tables directly: the
-- functions below are the only way in, so that no query can return an answer to someone it isn't
-- for. For the same reason they are NOT audited (audit_log.sql), which would keep every draft
-- forever, and NOT published to supabase_realtime, which would say when somebody is writing.
--
-- One person's review of a paper in one role. It outlives its assignment, which closing a paper
-- can delete.
create table if not exists public.reviews (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	assignment uuid default null references public.assignments (id) on delete set null,
	-- Who wrote it. Null once they erase their account.
	scholar uuid default null references public.scholars (id) on delete set null,
	role uuid default null references public.roles (id) on delete set null,
	role_name text not null,
	-- The form as it was when they started, so that changing it never alters a review under way:
	-- [{id, kind, prompt, help, options, required, word_limit, audience}], in order.
	form jsonb not null constraint reviews_form_check check (jsonb_typeof(form)='array'),
	-- What they have written so far, by question id. Only its writer ever sees this; submitting is
	-- what checks it and copies it to the tables below.
	draft jsonb not null default '{}'::jsonb constraint reviews_draft_check check (
		jsonb_typeof(draft)='object'
		and octet_length(draft::text)<=1000000
	),
	-- Counts saves, so that one made from a stale copy is refused rather than overwriting.
	revision integer not null default 1,
	created_at timestamp with time zone not null default now(),
	updated_at timestamp with time zone not null default now(),
	constraint reviews_once_unique unique (submission, role, scholar)
);

create index reviews_assignment_index on public.reviews using btree (assignment);

create index reviews_scholar_index on public.reviews using btree (scholar);

create index reviews_role_index on public.reviews using btree (role);

-- Each time it was submitted. A review with none is a draft.
create table if not exists public.review_versions (
	id uuid default gen_random_uuid() not null primary key,
	review uuid not null references public.reviews (id) on delete cascade,
	version integer not null,
	submitted_at timestamp with time zone not null default now(),
	constraint review_versions_unique unique (review, version)
);

-- What was submitted, with the wording and audience the writer was shown.
create table if not exists public.review_answers (
	version uuid not null references public.review_versions (id) on delete cascade,
	position integer not null,
	-- Not a foreign key, since a venue can delete the question.
	question uuid not null,
	kind public.review_question_kind not null,
	prompt text not null,
	audience public.review_audience not null,
	answer text not null,
	-- Where the answer comes on a scale, from 1 for the lowest label. For studying how answers are
	-- distributed; never shown to anyone.
	rank integer default null constraint review_answers_rank_check check ((rank is not null)=(kind='scale')),
	primary key (version, position)
);

--------------------------------------
-- Security
alter table public.reviews OWNER to postgres;

alter table public.review_versions OWNER to postgres;

alter table public.review_answers OWNER to postgres;

alter table public.reviews ENABLE row LEVEL SECURITY;

alter table public.review_versions ENABLE row LEVEL SECURITY;

alter table public.review_answers ENABLE row LEVEL SECURITY;

revoke all on table public.reviews,
public.review_versions,
public.review_answers
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- _review_form: what someone in this role is asked about this paper, in order. Empty if its venue
-- has written nothing for them, or it is reviewed elsewhere: people in the role don't review here.
create or replace function public._review_form (_submission uuid, _role uuid) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(jsonb_build_object(
		'id', q.id, 'kind', q.kind, 'prompt', q.prompt, 'help', q.help, 'options', to_jsonb(q.options),
		'required', q.required, 'word_limit', q.word_limit, 'audience', q.audience
	) order by q.rank), '[]'::jsonb)
	from public.review_questions q
	join public.submissions s on s.id = _submission and s.hosted and s.venue = q.venueid
	where q.roleid = _role
		and (cardinality(q.submission_types) = 0 or s.submission_type = any (q.submission_types));
$$;

alter function public._review_form (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._review_form (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _may_review: whether the caller can write and submit a review for this assignment now. They have
-- said they have no conflict, and the paper is still being reviewed. Being paid doesn't end it.
create or replace function public._may_review (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.assignments a
		join public.submissions s on s.id = a.submission
		join public.roles r on r.id = a.role
		where a.id = _assignment and a.scholar = (select auth.uid()) and a.approved
			and a.confirmed_at is not null and r.priority > 0
			and s.hosted and s.status = 'reviewing' and s.stage = 'checked'
			and not public._is_recused(s.id, a.scholar)
	);
$$;

alter function public._may_review (uuid) OWNER to "postgres";

revoke
execute on function public._may_review (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- start_review: begin the caller's review for an assignment, or return the one they have. Someone
-- taken off a paper and later put back finds what they had written.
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
	insert into public.reviews (submission, assignment, scholar, role, role_name, form)
	select _a.submission, _a.id, _a.scholar, _a.role, r.name, _form
	from public.roles r where r.id = _a.role
	returning id into _id;
	return _id;
end;
$$;

alter function public.start_review (uuid) OWNER to "postgres";

revoke
execute on function public.start_review (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.start_review (uuid) to authenticated;

-- save_review: replace what the caller has written, given the revision it was edited from. Works
-- whatever has become of the paper, so that nobody loses what they are typing.
create or replace function public.save_review (_review uuid, _revision integer, _answers jsonb) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews;
begin
	-- One answer for a review that is gone, somebody else's, or on a paper they are recused from.
	select * into _r from public.reviews r
	where r.id = _review and r.scholar = (select auth.uid()) and not public._is_recused(r.submission, r.scholar)
	for update;
	if not found then
		raise exception 'Review not found' using errcode = 'RR090';
	end if;
	if _r.revision <> _revision then
		raise exception 'This review was changed somewhere else' using errcode = 'RR050';
	end if;
	return query
	update public.reviews r
	set draft = _answers, revision = r.revision + 1, updated_at = now()
	where r.id = _review
	returning r.revision, r.updated_at;
end;
$$;

alter function public.save_review (uuid, integer, jsonb) OWNER to "postgres";

revoke
execute on function public.save_review (uuid, integer, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_review (uuid, integer, jsonb) to authenticated;

-- _tell_about_review: email whoever answers for the role that a review was submitted or revised:
-- those holding its approving role on the paper, failing them whoever invited the reviewer, and
-- failing them its editors. Says nothing of who wrote it, or what it says.
create or replace function public._tell_about_review (_review uuid, _event text) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews;
	_approver uuid;
	_told boolean := false;
begin
	select * into _r from public.reviews where id = _review;
	for _approver in
		select distinct a.scholar
		from public.assignments a
		join public.roles target on target.id = _r.role
		where a.submission = _r.submission and a.role = target.approver and a.approved
			and a.scholar is distinct from _r.scholar and not public._is_recused(_r.submission, a.scholar)
	loop
		perform public._tell_inviter(_r.submission, _r.role, _approver, _event);
		_told := true;
	end loop;
	if not _told then
		perform public._tell_inviter(_r.submission, _r.role, (
			select i.inviter from public.review_invitations i
			where i.submission = _r.submission and i.role = _r.role and i.scholar = _r.scholar and i.status = 'accepted'
			order by i.created_at desc limit 1
		), _event);
	end if;
end;
$$;

alter function public._tell_about_review (uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_about_review (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- submit_review: send the caller's draft, at the revision they checked, to those it is for. Doing it
-- again revises it, and every version is kept. The first also asks to be paid. Returns the version,
-- which is the last one if nothing has changed since, so that a double click sends one.
create or replace function public.submit_review (_review uuid, _revision integer) returns integer language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews;
	_q record;
	_answer text;
	_rank integer;
	_version uuid := gen_random_uuid();
	_last public.review_versions;
	_answers public.review_answers[] := '{}';
begin
	-- The paper first, as closing it does, so that it can't leave review while this is submitted.
	perform from public.submissions s
	where s.id = (select r.submission from public.reviews r where r.id = _review and r.scholar = (select auth.uid()))
	for update;
	select * into _r from public.reviews r
	where r.id = _review and r.scholar = (select auth.uid()) and not public._is_recused(r.submission, r.scholar)
	for update;
	if not found then
		raise exception 'Review not found' using errcode = 'RR090';
	end if;
	if _r.assignment is null or not public._may_review(_r.assignment) then
		raise exception 'You cannot review this paper now' using errcode = 'RR088';
	end if;
	if _r.revision <> _revision then
		raise exception 'This review was changed somewhere else' using errcode = 'RR050';
	end if;

	for _q in
		select f.position, q.id, q.kind, q.prompt, q.options, q.required, q.word_limit, q.audience
		from jsonb_array_elements(_r.form) with ordinality as f (question, position)
		cross join lateral jsonb_to_record(f.question) as q (
			id uuid, kind public.review_question_kind, prompt text, options text[],
			required boolean, word_limit integer, audience public.review_audience
		)
		order by f.position
	loop
		_answer := btrim(coalesce(_r.draft ->> _q.id::text, ''), E' \t\r\n');
		_rank := null;
		if _answer = '' then
			if _q.required then
				raise exception 'A required question has no answer' using errcode = 'RR091';
			end if;
			continue;
		end if;
		if _q.kind = 'text' then
			-- Counted as countWords() does in reviewForm.ts: marks alone aren't words.
			if _q.word_limit is not null and (
				select count(*) from regexp_split_to_table(_answer, '\s+') as word where word ~ '[[:alnum:]]'
			) > _q.word_limit then
				raise exception 'An answer is over its word limit' using errcode = 'RR091';
			end if;
		else
			_rank := array_position(_q.options, _answer);
			if _rank is null then
				raise exception 'An answer is not one of the choices' using errcode = 'RR091';
			end if;
			if _q.kind <> 'scale' then
				_rank := null;
			end if;
		end if;
		_answers := _answers || row(
			_version, _q.position, _q.id, _q.kind, _q.prompt, _q.audience, _answer, _rank
		)::public.review_answers;
	end loop;
	if cardinality(_answers) = 0 then
		raise exception 'The review is empty' using errcode = 'RR091';
	end if;

	select * into _last from public.review_versions v where v.review = _review order by v.version desc limit 1;
	if found and not exists (
		(select n.position, n.answer from unnest(_answers) n
		except select o.position, o.answer from public.review_answers o where o.version = _last.id)
		union all
		(select o.position, o.answer from public.review_answers o where o.version = _last.id
		except select n.position, n.answer from unnest(_answers) n)
	) then
		return _last.version;
	end if;

	insert into public.review_versions (id, review, version)
	values (_version, _review, coalesce(_last.version, 0) + 1);
	insert into public.review_answers select * from unnest(_answers);

	if _last.id is null then
		-- Submitting is asking to be paid, and there is nothing left to have more time for.
		update public.assignments set compensation_requested_at = coalesce(compensation_requested_at, now())
		where id = _r.assignment and not completed;
		delete from public.extension_requests where assignment = _r.assignment and status = 'open';
	end if;
	perform public._tell_about_review(_review, case when _last.id is null then 'ReviewSubmitted' else 'ReviewRevised' end);
	return coalesce(_last.version, 0) + 1;
end;
$$;

alter function public.submit_review (uuid, integer) OWNER to "postgres";

revoke
execute on function public.submit_review (uuid, integer)
from
	public,
	anon,
	service_role;

grant
execute on function public.submit_review (uuid, integer) to authenticated;

-- my_reviews: the caller's own reviews of a paper, with what they have written, submitted or not.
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
	open boolean
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.role_name, r.form, r.draft, r.revision, r.updated_at,
		(select max(v.submitted_at) from public.review_versions v where v.review = r.id),
		r.assignment is not null and public._may_review(r.assignment)
	from public.reviews r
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

-- paper_reviews: the only way to read a submitted review, as last submitted. Its writer reads their
-- own, and whoever answers for the writer's role reads all of it. Nobody else reads any, and nor does
-- an author or anyone recused, whatever else they are. Nothing here says that a draft exists.
create or replace function public.paper_reviews (_submission uuid) returns table (
	id uuid,
	assignment uuid,
	scholar uuid,
	role uuid,
	role_name text,
	version integer,
	submitted_at timestamp with time zone,
	-- [{question, kind, prompt, audience, answer}], in order
	answers jsonb
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.scholar, r.role, r.role_name, v.version, v.submitted_at, (
		select jsonb_agg(jsonb_build_object(
			'question', a.question, 'kind', a.kind, 'prompt', a.prompt, 'audience', a.audience, 'answer', a.answer
		) order by a.position)
		from public.review_answers a where a.version = v.id
	)
	from public.reviews r
	cross join lateral (
		select * from public.review_versions v where v.review = r.id order by v.version desc limit 1
	) v
	where r.submission = _submission
		and not public.is_recused(_submission)
		and (r.scholar = (select auth.uid()) or public.can_approve_assignment(_submission, r.role))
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

--------------------------------------
-- In a role with a review form, submitting a review is how to ask to be paid.
create or replace function public.request_compensation (_venue uuid, _externalid text, _role uuid) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_submission uuid;
	_priority integer;
	_a public.assignments;
	_recipients uuid[];
	_title text;
	_role_name text;
	_requester text;
	_tier text;
	_approver_role text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select s.id into _submission
	from public.submissions s
	where s.venue = _venue and s.externalid = btrim(coalesce(_externalid, ''))
		and (not s.hosted or exists (
			select 1 from public.assignments a
			where a.submission = s.id and a.role = _role and a.scholar = _caller and a.approved
		));
	if _submission is null then
		raise exception 'No submission with that manuscript ID at this venue'
			using errcode = 'RR020';
	end if;

	if public._review_form(_submission, _role) <> '[]'::jsonb then
		raise exception 'Submitting a review is how to ask in this role' using errcode = 'RR092';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;
	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	select * into _a
	from public.assignments a
	where a.submission = _submission and a.role = _role and a.scholar = _caller
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		if _a.declined_at is not null then
			raise exception 'This request was declined' using errcode = 'RR022';
		end if;
		update public.assignments
		set compensation_requested_at = coalesce(compensation_requested_at, now())
		where id = _a.id;
	else
		if _priority = 0 then
			raise exception 'Editors are compensated by marking a submission done'
				using errcode = 'RR023';
		end if;

		if not exists (
			select 1
			from public.volunteers v
			where v.roleid = _role
				and v.scholarid = _caller
				and v.accepted = 'accepted'
		) then
			raise exception 'Only volunteers in this role can request compensation for it'
				using errcode = 'RR024';
		end if;

		if exists (
			select 1 from public.submissions s
			where s.id = _submission and _caller = any (s.authors)
		) then
			raise exception 'Authors cannot request compensation for their own submission'
				using errcode = 'RR024';
		end if;

		insert into public.assignments (venue, submission, scholar, role, offer, approved, compensation_requested_at)
		values (_venue, _submission, _caller, _role, false, false, now());
	end if;

	-- The scholar seated in the role's approving role on this submission. Which of the three
	-- tiers answered is returned too, so the email can say whether the request is the
	-- recipient's to handle or only fell to them because nobody closer to it was seated.
	_tier := 'approver';
	select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission and a.approved and a.role = target.approver
		and a.scholar <> _caller
		and not public._is_recused(_submission, a.scholar);

	-- Failing that, the submission's editors.
	if cardinality(_recipients) = 0 then
		_tier := 'editors';
		select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority = 0
			and a.scholar <> _caller
			and not public._is_recused(_submission, a.scholar);
	end if;

	-- Failing that, the venue's admins.
	if cardinality(_recipients) = 0 then
		_tier := 'admins';
		select coalesce(array_agg(distinct x.scholar), array[]::uuid[]) into _recipients
		from (
			select unnest(v.admins) as scholar
			from public.venues v
			where v.id = _venue
		) x
		where x.scholar <> _caller
			and not public._is_recused(_submission, x.scholar);
	end if;

	select s.title into _title from public.submissions s where s.id = _submission;
	select r.name into _role_name from public.roles r where r.id = _role;
	select sc.name into _requester from public.scholars sc where sc.id = _caller;
	select ar.name into _approver_role
	from public.roles r
	join public.roles ar on ar.id = r.approver
	where r.id = _role;

	return jsonb_build_object(
		'submission', _submission,
		'recipients', to_jsonb(_recipients),
		'title', _title,
		'role', _role_name,
		'requester', _requester,
		'tier', _tier,
		'approver_role', _approver_role
	);
end;
$$;

-- Reviews are part of what is erased and exported.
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
		-- Only their writer may read what they haven't submitted, as with drafts of papers.
		'reviews', (select coalesce(jsonb_agg(
				case when _target = _caller then to_jsonb(r) else to_jsonb(r) - 'draft' end || jsonb_build_object('submitted', (
					select coalesce(jsonb_agg(to_jsonb(v) || jsonb_build_object('answers', (
						select jsonb_agg(to_jsonb(w) - 'version' order by w.position) from public.review_answers w where w.version = v.id
					)) order by v.version), '[]'::jsonb)
					from public.review_versions v where v.review = r.id
				))
			), '[]'::jsonb)
			from public.reviews r where r.scholar = _target
				and (_target = _caller or exists (select from public.review_versions v where v.review = r.id))),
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

-- Two new emails that venues can word.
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
	('ReviewerConflicted', 'ReviewerConflicted'),
	('ReviewInvitationAccepted', 'ReviewInvitationAccepted'),
	('ReviewInvitationCancelled', 'ReviewInvitationCancelled'),
	('ReviewInvitationDeclined', 'ReviewInvitationDeclined'),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('ReviewRevised', 'ReviewRevised'),
	('ReviewSubmitted', 'ReviewSubmitted'),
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

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewRevised', 'ReviewSubmitted', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');
