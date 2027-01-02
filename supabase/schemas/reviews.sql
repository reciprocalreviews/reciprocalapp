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
	-- What other reviewers call them, which outlives their name (reviewer_labels.sql).
	label uuid default null references public.reviewer_labels (id) on delete set null,
	-- Whether they were told, when they started, that other reviewers would see their name, and that
	-- none would read this before a decision. The venue can change either later for new reviews, but
	-- only its stricter choice applies to this one.
	named boolean not null default false,
	separate boolean not null default false,
	-- Likewise, whether they were told that the paper's authors would see their name after a decision
	named_to_authors boolean not null default false,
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

create index reviews_label_index on public.reviews using btree (label);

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

-- What whoever answers for the reviewer's role said about a review: accepted, which pays for it;
-- returned to be improved; or withheld from the paper's authors. All of them are kept, and the last
-- one stands.
create type public.review_outcome as enum('accepted', 'returned', 'withheld');

alter type public.review_outcome OWNER to "postgres";

create table if not exists public.review_decisions (
	-- Which came last
	id bigint generated always as identity primary key,
	review uuid not null references public.reviews (id) on delete cascade,
	-- What they had read when they decided
	version uuid not null references public.review_versions (id) on delete cascade,
	outcome public.review_outcome not null,
	-- Markdown: what to improve, or why it is withheld. The reviewer reads it.
	message text not null default '' constraint review_decisions_message_check check (
		char_length(message)<=20000
		and (outcome='accepted')=(btrim(message)='')
	),
	-- Whether the reviewer has been paid
	paid boolean not null,
	-- Who decided. The reviewer isn't told.
	decider uuid default null references public.scholars (id) on delete set null,
	created_at timestamp with time zone not null default now()
);

create index review_decisions_review_index on public.review_decisions using btree (review);

create index review_decisions_version_index on public.review_decisions using btree (version);

create index review_decisions_decider_index on public.review_decisions using btree (decider);

--------------------------------------
-- Security
alter table public.review_decisions OWNER to postgres;

alter table public.review_decisions ENABLE row LEVEL SECURITY;

alter table public.reviews OWNER to postgres;

alter table public.review_versions OWNER to postgres;

alter table public.review_answers OWNER to postgres;

alter table public.reviews ENABLE row LEVEL SECURITY;

alter table public.review_versions ENABLE row LEVEL SECURITY;

alter table public.review_answers ENABLE row LEVEL SECURITY;

revoke all on table public.review_decisions,
public.reviews,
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

-- _review_decision: the answer to a review that stands. None while it waits for one, which it does
-- again once a review returned to be improved is submitted again.
create or replace function public._review_decision (_review uuid) returns setof public.review_decisions language sql security definer stable
set
	search_path='' as $$
	select d.* from (
		select * from public.review_decisions where review = _review order by id desc limit 1
	) d
	where d.outcome <> 'returned' or d.version = (
		select v.id from public.review_versions v where v.review = _review order by v.version desc limit 1
	);
$$;

alter function public._review_decision (uuid) OWNER to "postgres";

revoke
execute on function public._review_decision (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _awaits_answer: whether someone submitted a review for this assignment that is still to be accepted
-- or withheld. Until it is, they can't be paid some other way, taken off the paper, or have it closed.
create or replace function public._awaits_answer (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.reviews r
		where r.assignment = _assignment
			and exists (select from public.review_versions v where v.review = r.id)
			and not exists (select from public._review_decision(r.id) d where d.outcome <> 'returned')
	);
$$;

alter function public._awaits_answer (uuid) OWNER to "postgres";

revoke
execute on function public._awaits_answer (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _owes_review: whether an assignment is in a role that writes reviews of its paper, and whoever holds
-- it has never submitted one. Until they do, their work isn't done, so it can't be paid for.
create or replace function public._owes_review (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.assignments a
		where a.id = _assignment and public._review_form(a.submission, a.role) <> '[]'::jsonb
			and not exists (
				select from public.reviews r
				join public.review_versions v on v.review = r.id
				where r.submission = a.submission and r.role = a.role and r.scholar = a.scholar
			)
	);
$$;

alter function public._owes_review (uuid) OWNER to "postgres";

revoke
execute on function public._owes_review (uuid)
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
			and not exists (
				select from public.reviews r
				cross join lateral public._review_decision(r.id) d
				where r.submission = s.id and r.role = a.role and r.scholar = a.scholar and d.outcome = 'withheld'
			)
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
	insert into public.reviews (submission, assignment, scholar, role, role_name, form, label, named, separate, named_to_authors)
	select _a.submission, _a.id, _a.scholar, _a.role, r.name, _form,
		public._label_reviewer(_a.submission, _a.scholar), v.reviewers_named, v.reviews_separate, not v.anonymous_assignments
	from public.roles r join public.venues v on v.id = r.venueid where r.id = _a.role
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

	-- Submitting is asking to be paid, and there is nothing left to have more time for. Also when it
	-- was returned to be improved, which had stopped asking.
	update public.assignments set compensation_requested_at = now()
	where id = _r.assignment and not completed and compensation_requested_at is null;
	delete from public.extension_requests where assignment = _r.assignment and status = 'open';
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

-- my_reviews: the caller's own reviews of a paper, with what they have written, submitted or not, and
-- how other reviewers will see them.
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
	separate boolean,
	named_to_authors boolean
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.role_name, r.form, r.draft, r.revision, r.updated_at,
		(select max(v.submitted_at) from public.review_versions v where v.review = r.id),
		r.assignment is not null and public._may_review(r.assignment),
		d.outcome, d.message, d.paid, d.created_at,
		l.label_set, l.item, r.named and venue.reviewers_named, r.separate or venue.reviews_separate,
		r.named_to_authors and not venue.anonymous_assignments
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

-- _reads_reviews: whether the caller has reviewed a paper, and so may read what others said of it. It
-- takes a submitted review of their own, still assigned, that no editor has withheld.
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

-- paper_reviews: how to read a submitted review, as last submitted. Earlier versions are read through
-- review_history (review_decisions.sql), and there is no other way. Nothing here says that a draft
-- exists. Who reads what:
--
-- * An author, or anyone recused, nothing, whatever else they are.
-- * Its writer, and whoever answers for the writer's role, all of it (`whole`).
-- * Others who have reviewed the paper, the answers that aren't for editors only, with its writer's
--   label. `partial` says that there were others. They learn nothing about how it was answered, and
--   can't read one that was withheld or is being improved, or that is kept separate until a decision. `hidden` says that they aren't told whose it is.
-- * Nobody else, any.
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
	-- A decision opens every review to those who wrote one, if the venue lets it.
	cross join (select coalesce(public._shared_after_decision(_submission) = 'reviews', false) as opened) o
	where r.submission = _submission
		and not public.is_recused(_submission)
		and (w.whole or (
			case when o.opened then d.outcome is distinct from 'withheld'
				else not r.separate and not venue.reviews_separate and coalesce(d.outcome = 'accepted', true) end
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
