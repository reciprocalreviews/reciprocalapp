-- Recommending, releasing and reading a decision about a paper reviewed here (#298).
alter table public.venues
add column discuss_after_decision boolean default false not null;

grant
update (discuss_after_decision) on public.venues to authenticated;

alter table public.reviews
add column named_to_authors boolean not null default false;

--------------------------------------
-- Schema
--
-- Deciding about a paper reviewed here (#59, #298): what someone recommends, and what an editor
-- releases to its authors. The functions are in decision_release.sql, and are the only way in.
--
-- Until a decision is released nothing may say there is one coming, so none of these tables is
-- audited (audit_log.sql) or published to supabase_realtime.
--
-- A decision someone is writing, whether to recommend or to release. Only its writer ever reads it.
create table if not exists public.decision_drafts (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	writer uuid not null references public.scholars (id) on delete cascade,
	-- Which of the venue's decisions, once chosen
	decision uuid default null references public.venue_decisions (id) on delete set null,
	-- Markdown to the paper's authors
	letter text not null default '' constraint decision_drafts_letter_check check (char_length(letter)<=20000),
	-- Markdown to the editors, for a recommendation
	note text not null default '' constraint decision_drafts_note_check check (char_length(note)<=20000),
	-- Counts saves, so that one made from a stale copy is refused rather than overwriting.
	revision integer not null default 1,
	updated_at timestamp with time zone not null default now(),
	constraint decision_drafts_once_unique unique (submission, writer)
);

create index decision_drafts_writer_index on public.decision_drafts using btree (writer);

create index decision_drafts_decision_index on public.decision_drafts using btree (decision);

-- What someone last recommended. A copy, so what the editors read changes only when they recommend
-- again. Authors and reviewers never learn of it.
create table if not exists public.decision_recommendations (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	-- Null once they erase their account
	writer uuid default null references public.scholars (id) on delete set null,
	role uuid default null references public.roles (id) on delete set null,
	role_name text not null,
	decision uuid default null references public.venue_decisions (id) on delete set null,
	outcome public.decision_outcome not null,
	name text not null,
	letter text not null,
	note text not null,
	created_at timestamp with time zone not null default now(),
	constraint decision_recommendations_once_unique unique (submission, writer)
);

create index decision_recommendations_writer_index on public.decision_recommendations using btree (writer);

create index decision_recommendations_role_index on public.decision_recommendations using btree (role);

create index decision_recommendations_decision_index on public.decision_recommendations using btree (decision);

-- What was decided, as its authors were told. It copies all it used from the venue, so that changing
-- or removing one of the venue's decisions never changes one already released.
create table if not exists public.released_decisions (
	-- Which came last
	id bigint generated always as identity primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	outcome public.decision_outcome not null constraint released_decisions_outcome_check check (outcome<>'desk_reject'),
	name text not null,
	letter text not null constraint released_decisions_letter_check check (btrim(letter)<>''),
	-- For a request to revise: the type of submission a revision is, what it costs, and when it's due
	revision_type uuid default null references public.submission_types (id) on delete set null,
	revision_cost integer default null,
	due_at timestamp with time zone default null,
	-- What the venue let reviewers read when it was released
	reviewers_see public.decision_sharing not null,
	-- Who released it. Authors and reviewers aren't told.
	decider uuid default null references public.scholars (id) on delete set null,
	created_at timestamp with time zone not null default now(),
	constraint released_decisions_revise_check check (
		(outcome='revise')=(revision_cost is not null)
		and (
			outcome='revise'
			or (
				revision_type is null
				and due_at is null
			)
		)
	)
);

create index released_decisions_submission_index on public.released_decisions using btree (submission);

create index released_decisions_type_index on public.released_decisions using btree (revision_type);

create index released_decisions_decider_index on public.released_decisions using btree (decider);

--------------------------------------
-- Security
alter table public.decision_drafts OWNER to postgres;

alter table public.decision_recommendations OWNER to postgres;

alter table public.released_decisions OWNER to postgres;

alter table public.decision_drafts ENABLE row LEVEL SECURITY;

alter table public.decision_recommendations ENABLE row LEVEL SECURITY;

alter table public.released_decisions ENABLE row LEVEL SECURITY;

revoke all on table public.decision_drafts,
public.decision_recommendations,
public.released_decisions
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- _shared_after_decision: what a paper's latest decision lets its reviewers read, or null before one.
create or replace function public._shared_after_decision (_submission uuid) returns public.decision_sharing language sql security definer stable
set
	search_path='' as $$
	select d.reviewers_see from public.released_decisions d
	where d.submission = _submission order by d.id desc limit 1;
$$;

alter function public._shared_after_decision (uuid) OWNER to "postgres";

revoke
execute on function public._shared_after_decision (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _decided: whether a paper's authors were sent a decision.
create or replace function public._decided (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (select from public.released_decisions d where d.submission = _submission);
$$;

alter function public._decided (uuid) OWNER to "postgres";

revoke
execute on function public._decided (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

drop function public.my_reviews (uuid);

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

create or replace function public._review_to_answer (_review uuid, _version integer) returns public.reviews language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews;
begin
	perform from public.submissions s
	where s.id = (select r.submission from public.reviews r where r.id = _review)
	for update;
	select * into _r from public.reviews where id = _review for update;
	if public.can_approve_assignment(_r.submission, _r.role) is not true then
		raise exception 'You cannot answer this review' using errcode = '42501';
	end if;
	if not exists (
		select from public.submissions s
		where s.id = _r.submission and s.hosted and s.status = 'reviewing' and s.stage in ('checked', 'decided')
	) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _version is distinct from (select max(v.version) from public.review_versions v where v.review = _review) then
		raise exception 'This review was changed since you read it' using errcode = 'RR093';
	end if;
	return _r;
end;
$$;

create or replace function public.accept_review (
	_review uuid,
	_version integer,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews := public._review_to_answer(_review, _version);
	_decision bigint;
begin
	if public._decided(_r.submission) and exists (select from public._review_decision(_review)) then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	end if;
	_decision := public._decide_review(_review, 'accepted', '', true);
	if not exists (select from public.assignments a where a.id = _r.assignment and not a.completed) then
		return jsonb_build_object('status', 'recorded');
	end if;
	return public._pay_for_review(_r.assignment, _decision, _payment_purpose_template, _mint_purpose_template);
end;
$$;

create or replace function public.return_review (
	_review uuid,
	_version integer,
	_message text,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews := public._review_to_answer(_review, _version);
begin
	if public._decided(_r.submission) then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	end if;
	if btrim(coalesce(_message, '')) = '' then
		raise exception 'Say what to improve' using errcode = '22023';
	end if;
	if _due_at is null or _due_at <= now() or _due_at > now() + interval '366 days' then
		raise exception 'The review has to be due within the next year' using errcode = 'RR078';
	end if;
	-- Not once it was accepted, withheld or paid for, nor from someone who can no longer open it.
	if exists (select from public._review_decision(_review)) then
		raise exception 'This review was already answered' using errcode = 'RR093';
	end if;
	if _r.assignment is null or not public._reviewing_seat(_r.assignment) or public._is_recused(_r.submission, _r.scholar) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	perform public._decide_review(_review, 'returned', _message, false);
	-- They are working again, so nobody is reminded to pay them until they submit it.
	update public.assignments set due_at = _due_at, compensation_requested_at = null where id = _r.assignment;
	perform public._use_messages(_messages, array['ReviewReturned'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewReturned', sc.id, null, s.venue, sc.email, null, null, jsonb_build_array(
		s.title, v.title, coalesce(v.slug, v.id::text), s.id::text, _review::text,
		to_char(_due_at at time zone 'UTC', 'FMMonth FMDD, YYYY')
	)
	from public.scholars sc
	join public.submissions s on s.id = _r.submission
	join public.venues v on v.id = s.venue
	where sc.id = _r.scholar and sc.email is not null;
	perform public._use_messages(null, '{}', null);
end;
$$;

create or replace function public.withhold_review (
	_review uuid,
	_version integer,
	_reason text,
	_payment_purpose_template text,
	_mint_purpose_template text,
	-- Left out only when there is nothing to decide: nobody guesses.
	_pay boolean default null,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.reviews := public._review_to_answer(_review, _version);
	_v public.venues;
	_owed boolean;
	_before boolean;
	_decision bigint;
	_result jsonb := jsonb_build_object('status', 'recorded');
begin
	if public._decided(_r.submission) then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	end if;
	if btrim(coalesce(_reason, '')) = '' then
		raise exception 'Say why it is withheld' using errcode = '22023';
	end if;
	select v.* into _v from public.venues v
	join public.submissions s on s.venue = v.id where s.id = _r.submission;
	select not a.completed, a.completed into _owed, _before from public.assignments a where a.id = _r.assignment for update;
	_owed := coalesce(_owed, false);
	_before := coalesce(_before, false);
	if _owed and _pay is null and not _v.payment_free then
		raise exception 'Say whether to pay for it' using errcode = '22023';
	end if;
	_decision := public._decide_review(_review, 'withheld', _reason, _before or (_owed and coalesce(_pay, false)));
	if _owed and coalesce(_pay, false) then
		_result := public._pay_for_review(_r.assignment, _decision, _payment_purpose_template, _mint_purpose_template);
		if _result ->> 'status' <> 'transferred' then
			return _result;
		end if;
	elsif _owed then
		update public.assignments set approved = false, offer = false, compensation_requested_at = null
		where id = _r.assignment;
	end if;

	perform public._use_messages(_messages, array['ReviewWithheld'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewWithheld', sc.id, null, _v.id, sc.email, null, null, jsonb_build_array(
		s.title, _v.title, coalesce(_v.slug, _v.id::text), s.id::text,
		-- Someone with a conflict can't open it.
		case when public._is_recused(s.id, sc.id) then '' else _review::text end,
		case when not _v.payment_free then coalesce(_result ->> 'amount', '') else '' end,
		case when not _v.payment_free and not _before and _result ->> 'amount' is null then _v.title else '' end,
		case when not _v.payment_free and _before then _v.title else '' end
	)
	from public.scholars sc
	join public.submissions s on s.id = _r.submission
	where sc.id = _r.scholar and sc.email is not null;
	perform public._use_messages(null, '{}', null);
	return _result;
end;
$$;

create or replace function public._awaiting_check (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.stage not in ('checked', 'decided') and s.status = 'reviewing'
	);
$$;

create or replace function public.review_waits_for_payment () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if tg_table_name = 'submissions' then
		if new.stage = 'withdrawn' then
			raise exception 'The authors withdrew this submission' using errcode = 'RR056';
		end if;
		if new.stage = 'rejected' then
			raise exception 'An editor rejected this submission' using errcode = 'RR074';
		end if;
		if new.stage = 'decided' then
			raise exception 'A decision about this submission was released' using errcode = 'RR104';
		end if;
		if public._awaiting_payment(new.id) then
			raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
		end if;
		if public._awaiting_check(new.id) then
			raise exception 'An editor has not checked this submission' using errcode = 'RR072';
		end if;
	elsif (select r.priority from public.roles r where r.id = new.role) = 0 then
		return new;
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'withdrawn' and s.status = 'reviewing'
	) then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'rejected' and s.status = 'reviewing'
	) then
		raise exception 'An editor rejected this submission' using errcode = 'RR074';
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'decided' and s.status = 'reviewing'
	) then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	elsif public._awaiting_payment(new.submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	elsif public._awaiting_check(new.submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	return new;
end;
$$;

create or replace function public.scholar_tasks () returns table (
	assignment uuid,
	submission uuid,
	title text,
	venue uuid,
	role uuid,
	role_name text,
	priority integer,
	state text
) language sql security definer stable
set
	"search_path" to '' as $$
	with mine as (
		select a.id as assignment, a.submission, r.id as role, r.name as role_name, r.priority
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.scholar = (select auth.uid())
			and a.approved
			and not a.completed
			and a.compensation_requested_at is null
	)
	select
		m.assignment,
		s.id,
		s.title,
		s.venue,
		m.role,
		m.role_name,
		m.priority,
		case
			when m.priority > 0 then 'assigned'
			when s.stage in ('withdrawn', 'rejected', 'decided') then 'ready'
			when not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			) then 'unstaffed'
			else 'ready'
		end
	from mine m
	join public.submissions s on s.id = m.submission
	where m.priority > 0
		or (
			s.status = 'reviewing'
			and not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission
					and o.approved
					and not o.completed
					and orr.priority > 0
			)
			and (not s.hosted or s.stage in ('withdrawn', 'rejected', 'decided') or exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			))
		)
	order by s.created_at desc, m.assignment;
$$;

create or replace function public.set_submissions_open_to_volunteers (_venue uuid, _submissions uuid[], _open boolean) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _s.status = 'done' then
			_verdict := 'done';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _open and _s.stage = 'withdrawn' then
			_verdict := 'withdrawn';
		elsif _open and _s.stage = 'rejected' then
			_verdict := 'rejected';
		elsif _open and _s.stage = 'decided' then
			_verdict := 'decided';
		elsif _open and _s.offers_closed and public._awaiting_payment(_id) then
			_verdict := 'unpaid';
		elsif _open and _s.offers_closed and public._awaiting_check(_id) then
			_verdict := 'unchecked';
		else
			update public.submissions set offers_closed = not _open where id = _id;
			_verdict := 'updated';
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

create or replace function public.delete_submissions (_venue uuid, _submissions uuid[]) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _s.stage = 'decided' then
			_verdict := 'decided';
		elsif exists (
			select 1 from public.transactions t
			where t.id = any(_s.transactions) and t.status <> 'declined'
		) then
			_verdict := 'charged';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		else
			delete from public.conflicts where submissionid = _id;
			delete from public.submissions where id = _id;
			_verdict := 'deleted';
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;

	return jsonb_build_object('rows', _rows);
end;
$$;

create or replace function public.refund_submissions (
	_venue uuid,
	_submissions uuid[],
	_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := public._authorize_bulk_submissions(_venue);
	_id uuid;
	_s public.submissions;
	_verdict text;
	_rows jsonb := '[]'::jsonb;
	_path text;
	_purpose text;
	_refunded jsonb;
begin
	if _submissions is null or cardinality(_submissions) = 0 then
		raise exception 'No submissions provided';
	end if;

	select coalesce(v.slug, v.id::text) into _path from public.venues v where v.id = _venue;
	-- One wording for every author told, written for this once (#328).
	perform public._use_messages(_messages, array['SubmissionRefunded'], _caller);

	for _id in select distinct x from unnest(_submissions) as x
	loop
		select * into _s from public.submissions where id = _id and venue = _venue for update;
		if not found then
			_verdict := 'missing';
		elsif _caller = any(_s.authors) or public.isConflicted(_s.id) then
			_verdict := 'recused';
		elsif _s.stage = 'rejected' then
			-- reject_submission has already returned its payments, or settled that they stay.
			_verdict := 'rejected';
		elsif _s.stage = 'decided' then
			_verdict := 'decided';
		elsif exists (
			select 1 from public.assignments a where a.submission = _id and a.completed
		) then
			_verdict := 'paid';
		elsif _s.stage = 'withdrawn' then
			-- Likewise withdraw_submission.
			_verdict := 'withdrawn';
		else
			_purpose := replace(
				replace(_purpose_template, '{title}', coalesce(nullif(btrim(_s.title), ''), _s.externalid)),
				'{id}', _s.externalid
			);
			-- Each submission settles in a subtransaction of its own, so that one the reserve
			-- cannot cover (RR003) is undone alone and marked short, and the rest carry on.
			begin
				-- Who to tell, and how much each got back.
				_refunded := public._refund_authors(
					_id, _caller, _purpose, 'The submission was withdrawn and its payments returned.', true, 0
				);

				-- Money moved, or a charge they were asked to approve vanished: always told.
				insert into public.emails (event, scholar, sender, venue, email, args)
				select
					'SubmissionRefunded',
					sc.id,
					null,
					_venue,
					sc.email,
					jsonb_build_array(
						coalesce(nullif(btrim(_s.title), ''), 'a submission'),
						_s.externalid,
						r.value,
						_path
					)
				from jsonb_each_text(_refunded) r
				join public.scholars sc on sc.id = r.key::uuid
				where sc.email is not null;

				delete from public.conflicts where submissionid = _id;
				delete from public.submissions where id = _id;
				_verdict := 'refunded';
			exception when sqlstate 'RR003' then
				perform set_config('app.txn', '', true);
				_verdict := 'short';
			end;
		end if;

		_rows := _rows || jsonb_build_object(
			'submission', _id,
			'externalid', case when _verdict <> 'missing' then _s.externalid end,
			'verdict', _verdict
		);
	end loop;
	perform public._use_messages(null, '{}', null);

	return jsonb_build_object('rows', _rows);
end;
$$;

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
			and not exists (
				select from public.assignments a
				where a.submission = o.id and a.approved and not a.completed and public._awaits_answer(a.id)
			)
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
		where _action = 'refund' and coalesce(o.stage not in ('rejected', 'withdrawn', 'decided'), true)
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
	elsif _s.stage = 'decided' then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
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

create or replace function public._conversation_open (_conversation uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission
		join public.venues v on v.id = s.venue
		where c.id = _conversation and s.hosted and s.stage <> 'withdrawn'
			and (c.kind = 'authors' or (s.status = 'reviewing' and s.stage <> 'rejected' and case c.kind
				when 'editors' then true
				when 'reviewers' then s.stage <> 'decided' or v.discuss_after_decision
				else public._reviewer_in(c.id, c.reviewer)
			end))
	);
$$;

-- Recommending, releasing and reading a decision about a paper reviewed here (#59, #298). The tables
-- are in paper_decisions.sql.
--------------------------------------
-- Schema
-- Exactly which version of each review its authors can read, fixed when the decision was released.
create table if not exists public.released_reviews (
	decision bigint not null references public.released_decisions (id) on delete cascade,
	version uuid not null references public.review_versions (id) on delete cascade,
	primary key (decision, version)
);

create index released_reviews_version_index on public.released_reviews using btree (version);

alter table public.released_reviews OWNER to postgres;

alter table public.released_reviews ENABLE row LEVEL SECURITY;

revoke all on table public.released_reviews
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Who
-- _decision_part: what the caller can do about a decision on a paper reviewed here. Its editors
-- decide, and so does anyone assigned in a role the venue lets decide. Nobody recused does either.
create or replace function public._decision_part (_submission uuid) returns public.decision_part language sql security definer stable
set
	search_path='' as $$
	select case
		when public.is_recused(_submission) then 'none'
		when public._edits_submission(_submission) then 'decides'
		else coalesce((
			select r.decision_part from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved
			order by r.decision_part desc limit 1
		), 'none')
	end::public.decision_part
	from public.submissions s where s.id = _submission and s.hosted;
$$;

alter function public._decision_part (uuid) OWNER to "postgres";

revoke
execute on function public._decision_part (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Writing
-- my_decision: what the caller can do about a decision, and what they have written. Nothing for
-- someone with no part in it.
create or replace function public.my_decision (_submission uuid) returns table (
	part public.decision_part,
	decision uuid,
	letter text,
	note text,
	-- 0 before the first save
	revision integer,
	updated_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select p.part, d.decision, coalesce(d.letter, ''), coalesce(d.note, ''), coalesce(d.revision, 0), d.updated_at
	from (select public._decision_part(_submission) as part) p
	left join public.decision_drafts d on d.submission = _submission and d.writer = (select auth.uid())
	where p.part <> 'none';
$$;

alter function public.my_decision (uuid) OWNER to "postgres";

revoke
execute on function public.my_decision (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.my_decision (uuid) to authenticated;

-- save_decision: replace what the caller has written, given the revision it was edited from.
create or replace function public.save_decision (
	_submission uuid,
	_revision integer,
	_decision uuid default null,
	_letter text default '',
	_note text default ''
) returns table (
	revision integer,
	updated_at timestamp with time zone
) language plpgsql security definer
set
	search_path='' as $$
begin
	if public._decision_part(_submission) is not distinct from 'none' or public._decision_part(_submission) is null then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['checked']::public.submission_stage[]);
	if _decision is not null and not exists (
		select from public.venue_decisions d
		join public.submissions s on s.venue = d.venueid
		where d.id = _decision and s.id = _submission and d.outcome <> 'desk_reject'
	) then
		raise exception 'The venue does not offer that decision' using errcode = 'RR100';
	end if;
	if _revision = 0 then
		return query
		insert into public.decision_drafts as d (submission, writer, decision, letter, note)
		values (_submission, (select auth.uid()), _decision, coalesce(_letter, ''), coalesce(_note, ''))
		on conflict (submission, writer) do nothing
		returning d.revision, d.updated_at;
	else
		return query
		update public.decision_drafts d
		set decision = _decision, letter = coalesce(_letter, ''), note = coalesce(_note, ''),
			revision = d.revision + 1, updated_at = now()
		where d.submission = _submission and d.writer = (select auth.uid()) and d.revision = _revision
		returning d.revision, d.updated_at;
	end if;
	if not found then
		raise exception 'This was changed somewhere else' using errcode = 'RR050';
	end if;
end;
$$;

alter function public.save_decision (uuid, integer, uuid, text, text) OWNER to "postgres";

revoke
execute on function public.save_decision (uuid, integer, uuid, text, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_decision (uuid, integer, uuid, text, text) to authenticated;

-- _decision_to_send: the caller's draft at the revision they read, if it is complete, with the
-- venue's decision it chose. The caller has locked the paper.
create or replace function public._decision_to_send (
	_submission uuid,
	_revision integer,
	out draft public.decision_drafts,
	out choice public.venue_decisions
) language plpgsql security definer
set
	search_path='' as $$
begin
	select d.* into draft from public.decision_drafts d
	where d.submission = _submission and d.writer = (select auth.uid()) for update;
	if draft.id is null or draft.revision is distinct from _revision then
		raise exception 'This was changed somewhere else' using errcode = 'RR050';
	end if;
	select d.* into choice from public.venue_decisions d
	join public.submissions s on s.venue = d.venueid
	where d.id = draft.decision and s.id = _submission and d.outcome <> 'desk_reject'
		-- One that asks for a revision has to say what type of submission that is.
		and (d.outcome <> 'revise' or d.revision_type is not null)
	for share of d;
	if choice.id is null then
		raise exception 'The venue does not offer that decision' using errcode = 'RR100';
	end if;
	draft.letter := btrim(draft.letter, E' \t\n\r');
	draft.note := btrim(draft.note, E' \t\n\r');
	if draft.letter = '' then
		raise exception 'A decision needs a letter to the authors' using errcode = 'RR101';
	end if;
end;
$$;

alter function public._decision_to_send (uuid, integer) OWNER to "postgres";

revoke
execute on function public._decision_to_send (uuid, integer)
from
	public,
	anon,
	authenticated,
	service_role;

-- recommend_decision: give the editors what the caller has written. Doing it again replaces it, and
-- tells them again unless nothing changed.
create or replace function public.recommend_decision (
	_submission uuid,
	_revision integer,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_to_send record;
	_role public.roles;
begin
	if public._decision_part(_submission) is distinct from 'recommends' then
		raise exception 'You cannot recommend a decision about this paper' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['checked']::public.submission_stage[]);
	_to_send := public._decision_to_send(_submission, _revision);
	select r.* into _role from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.scholar = (select auth.uid()) and a.approved and r.decision_part = 'recommends'
	order by r.priority, r.id limit 1;
	insert into public.decision_recommendations as r (
		submission, writer, role, role_name, decision, outcome, name, letter, note
	) values (
		_submission, (select auth.uid()), _role.id, _role.name, (_to_send.choice).id, (_to_send.choice).outcome,
		btrim((_to_send.choice).name), (_to_send.draft).letter, (_to_send.draft).note
	)
	on conflict (submission, writer) do update
	set role = excluded.role, role_name = excluded.role_name, decision = excluded.decision, outcome = excluded.outcome,
		name = excluded.name, letter = excluded.letter, note = excluded.note, created_at = now()
	where (r.outcome, r.name, r.letter, r.note) is distinct from (excluded.outcome, excluded.name, excluded.letter, excluded.note);
	if not found then
		return;
	end if;
	perform public._use_messages(_messages, array['DecisionRecommended'], (select auth.uid()));
	perform public._tell_handlers(_submission, 'DecisionRecommended');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.recommend_decision (uuid, integer, jsonb) OWNER to "postgres";

revoke
execute on function public.recommend_decision (uuid, integer, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.recommend_decision (uuid, integer, jsonb) to authenticated;

-- paper_recommendations: what was recommended, for whoever decides, and to each person their own.
create or replace function public.paper_recommendations (_submission uuid) returns table (
	id uuid,
	writer uuid,
	role_name text,
	decision uuid,
	outcome public.decision_outcome,
	name text,
	letter text,
	note text,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.writer, r.role_name, r.decision, r.outcome, r.name, r.letter, r.note, r.created_at
	from public.decision_recommendations r
	cross join (select public._decision_part(_submission) as part) p
	where r.submission = _submission
		and (p.part = 'decides' or (p.part = 'recommends' and r.writer = (select auth.uid())))
	order by r.created_at, r.id;
$$;

alter function public.paper_recommendations (uuid) OWNER to "postgres";

revoke
execute on function public.paper_recommendations (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_recommendations (uuid) to authenticated;

--------------------------------------
-- What authors read
-- _reviews_for_authors: these versions of a paper's reviews as its authors read them. Both the
-- preview and the released decision come from here, so that they can't differ.
--
-- Only answers the form said were for authors, and no review with none. A label stands in for the
-- writer, unless they were told when they started that authors would see their name and the venue
-- still shows it. Ordered by label, since the order they arrived could say whose is whose.
create or replace function public._reviews_for_authors (_versions uuid[]) returns jsonb language sql security definer stable
set
	search_path='' as $$
	select coalesce(jsonb_agg(jsonb_build_object(
		'label_set', l.label_set, 'label_item', l.item, 'role_name', r.role_name,
		'hidden', not n.named, 'scholar', case when n.named then r.scholar end, 'answers', a.answers
	) order by l.label_set, l.item, r.role_name, r.id), '[]'::jsonb)
	from public.review_versions v
	join public.reviews r on r.id = v.review
	join public.submissions s on s.id = r.submission
	join public.venues venue on venue.id = s.venue
	left join public.reviewer_labels l on l.id = r.label
	cross join lateral (select r.named_to_authors and not venue.anonymous_assignments as named) n
	cross join lateral (
		select jsonb_agg(jsonb_build_object(
			'question', x.question, 'kind', x.kind, 'prompt', x.prompt, 'audience', x.audience, 'answer', x.answer
		) order by x.position) as answers
		from public.review_answers x where x.version = v.id and x.audience = 'authors'
	) a
	where v.id = any (_versions) and a.answers is not null;
$$;

alter function public._reviews_for_authors (uuid[]) OWNER to "postgres";

revoke
execute on function public._reviews_for_authors (uuid[])
from
	public,
	anon,
	authenticated,
	service_role;

-- _versions_to_release: the latest version of every review of a paper that wasn't withheld, sorted.
create or replace function public._versions_to_release (_submission uuid) returns uuid[] language sql security definer stable
set
	search_path='' as $$
	select coalesce(array_agg(v.id order by v.id), '{}')
	from public.reviews r
	cross join lateral (
		select x.id from public.review_versions x where x.review = r.id order by x.version desc limit 1
	) v
	where r.submission = _submission
		and not exists (select from public._review_decision(r.id) d where d.outcome = 'withheld');
$$;

alter function public._versions_to_release (uuid) OWNER to "postgres";

revoke
execute on function public._versions_to_release (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _leaves_on_decision: who releasing a decision takes off a paper: anyone still to submit a review
-- of it. Not whoever assigns others or has a part in deciding, whose own work is that.
create or replace function public._leaves_on_decision (_submission uuid) returns setof public.assignments language sql security definer stable
set
	search_path='' as $$
	select a.* from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.approved and not a.completed
		and r.priority > 0 and r.decision_part = 'none'
		and not exists (select from public.roles target where target.approver = r.id)
		and public._owes_review(a.id);
$$;

alter function public._leaves_on_decision (uuid) OWNER to "postgres";

revoke
execute on function public._leaves_on_decision (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _reviewed_paper: who submitted a review of a paper and is told its outcome, and whether theirs was
-- withheld, which is all that they then learn.
create or replace function public._reviewed_paper (_submission uuid) returns table (scholar uuid, withheld boolean) language sql security definer stable
set
	search_path='' as $$
	select r.scholar, bool_and(exists (select from public._review_decision(r.id) d where d.outcome = 'withheld'))
	from public.reviews r
	where r.submission = _submission and r.scholar is not null and not public._is_recused(_submission, r.scholar)
		and exists (select from public.review_versions v where v.review = r.id)
	group by r.scholar;
$$;

alter function public._reviewed_paper (uuid) OWNER to "postgres";

revoke
execute on function public._reviewed_paper (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- decision_preview: what releasing a decision now would send a paper's authors, and anything unusual
-- about it, for whoever decides. `improving` has to be settled first. The rest are warnings:
--
--   too_few         more reviews the venue's roles ask for
--   unsubmitted     people who would be taken off the paper
--   invited         invitations that would be cancelled
--   messages        others' messages from the last three days that the caller may read
--   unrecommended   people assigned to recommend who haven't
--   conflicted      reviews by someone with a conflict
--   nothing         reviews with no answer for authors, which they won't be told of
--   author_changes  changes to its authors that were asked for, and would be cancelled
create or replace function public.decision_preview (_submission uuid) returns table (
	versions uuid[],
	reviews jsonb,
	improving integer,
	-- How many people would be told the outcome
	reviewers integer,
	warnings jsonb
) language sql security definer stable
set
	search_path='' as $$
	select v.versions, x.reviews,
		(select count(*) from public.reviews r where r.submission = _submission
			and exists (select from public._review_decision(r.id) d where d.outcome = 'returned'))::integer,
		(select count(*) from public._reviewed_paper(_submission))::integer,
		jsonb_build_object(
			'too_few', (
				select coalesce(sum(greatest(r.people_needed - (
					select count(*) from public.review_versions w
					join public.reviews n on n.id = w.review
					where w.id = any (v.versions) and n.role = r.id
				), 0)), 0)
				from public.roles r
				join public.submissions s on s.id = _submission and s.venue = r.venueid
				where r.priority > 0 and public._review_form(_submission, r.id) <> '[]'::jsonb
			),
			'unsubmitted', (select count(*) from public._leaves_on_decision(_submission)),
			'invited', (select count(*) from public.review_invitations i where i.submission = _submission and i.status = 'invited'),
			'messages', (
				select count(*) from public.paper_messages m
				join public.paper_conversations c on c.id = m.conversation
				where c.submission = _submission and m.withdrawn_at is null and m.created_at > now() - interval '3 days'
					and m.writer is distinct from (select auth.uid())
					and public._in_conversation(c.id, (select auth.uid()))
			),
			'unrecommended', (
				select count(distinct a.scholar) from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = _submission and a.approved and r.decision_part = 'recommends'
					and a.scholar is distinct from (select auth.uid()) and not public._is_recused(_submission, a.scholar)
					and not exists (
						select from public.decision_recommendations x where x.submission = _submission and x.writer = a.scholar
					)
			),
			'conflicted', (
				select count(*) from public.review_versions w
				join public.reviews n on n.id = w.review
				where w.id = any (v.versions) and public._is_recused(_submission, n.scholar)
			),
			'nothing', cardinality(v.versions) - jsonb_array_length(x.reviews),
			'author_changes', (
				select count(*) from public.author_change_requests q where q.submission = _submission and q.status = 'proposed'
			)
		)
	from (select public._versions_to_release(_submission) as versions) v
	cross join lateral (select public._reviews_for_authors(v.versions) as reviews) x
	where public._decision_part(_submission) = 'decides'
		and exists (select from public.submissions s where s.id = _submission and s.stage = 'checked' and s.status = 'reviewing');
$$;

alter function public.decision_preview (uuid) OWNER to "postgres";

revoke
execute on function public.decision_preview (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.decision_preview (uuid) to authenticated;

--------------------------------------
-- Releasing
-- release_decision: send a paper's authors the decision the caller wrote, with the reviews they saw in
-- the preview. Reviewing stops at the same moment: whoever still owes a review is taken off the paper,
-- invitations are cancelled, and nothing about the reviews can change except that one waiting for an
-- answer can still be accepted, which pays for it.
create or replace function public.release_decision (
	_submission uuid,
	_revision integer,
	_versions uuid[],
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_editor boolean := public._edits_submission(_submission);
	_s public.submissions;
	_v public.venues;
	_to_send record;
	_choice public.venue_decisions;
	_ready uuid[];
	_about jsonb;
	_id bigint;
begin
	if public._decision_part(_submission) is distinct from 'decides' then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	-- Submitting a review and answering one both lock the paper first, so neither can change what is
	-- about to be released.
	perform public._paper_at_stage(_submission, array['checked']::public.submission_stage[]);
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	_to_send := public._decision_to_send(_submission, _revision);
	_choice := _to_send.choice;
	if exists (
		select from public.reviews r cross join lateral public._review_decision(r.id) d
		where r.submission = _submission and d.outcome = 'returned'
	) then
		raise exception 'A review is still being improved' using errcode = 'RR102';
	end if;
	_ready := public._versions_to_release(_submission);
	if _ready is distinct from (select coalesce(array_agg(x order by x), '{}') from unnest(_versions) x) then
		raise exception 'The reviews changed since you read them' using errcode = 'RR103';
	end if;
	perform from public.assignments a where a.submission = _submission order by a.id for update;

	insert into public.released_decisions (
		submission, outcome, name, letter, revision_type, revision_cost, due_at, reviewers_see, decider
	)
	select _submission, _choice.outcome, btrim(_choice.name), (_to_send.draft).letter, t.id, t.submission_cost,
		-- The end of the day, in UTC, as every other due date here is.
		(date_trunc('day', now() at time zone 'utc') + make_interval(days => _choice.due_days, hours => 23, mins => 59, secs => 59)) at time zone 'utc',
		_v.reviewers_see, _caller
	from (select) one
	left join public.submission_types t on t.id = _choice.revision_type and _choice.outcome = 'revise'
	returning id into _id;
	insert into public.released_reviews (decision, version) select _id, x from unnest(_ready) x;

	_about := jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text);
	perform public._use_messages(
		_messages, array['DecisionReleased', 'DecisionToReviewer', 'ReviewNotNeeded', 'DecisionToClose'], _caller
	);
	-- Not what was decided, which would otherwise be read in a list of emails.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionReleased', sc.id, null, _v.id, sc.email, null, null, _about
	from public.scholars sc where sc.id = any (_s.authors) and sc.email is not null;
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionToReviewer', sc.id, null, _v.id, sc.email, null, null, _about || to_jsonb(btrim(_choice.name))
	from public._reviewed_paper(_submission) r
	join public.scholars sc on sc.id = r.scholar
	where sc.email is not null and sc.id <> _caller and public.notification_allowed(sc.id, 'DecisionToReviewer');
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'ReviewNotNeeded', sc.id, null::uuid, _v.id, sc.email, null, null,
		jsonb_build_array(_s.title, _v.title, case when _v.payment_free then '' else _v.title end)
	from public._leaves_on_decision(_submission) a
	join public.scholars sc on sc.id = a.scholar
	where sc.email is not null and not public._is_recused(_submission, sc.id);
	-- Whoever closes it out, when someone else decided.
	if _editor then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) 'DecisionToClose', sc.id, null::uuid, _v.id, sc.email, null, null, _about
		from public.assignments a
		join public.roles r on r.id = a.role
		join public.scholars sc on sc.id = a.scholar
		where a.submission = _submission and a.approved and r.priority = 0 and a.scholar <> _caller
			and sc.email is not null and not public._is_recused(_submission, a.scholar);
	else
		perform public._tell_handlers(_submission, 'DecisionToClose');
	end if;
	perform public._use_messages(null, '{}', null);

	delete from public.assignments where id in (select l.id from public._leaves_on_decision(_submission) l);
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';
	delete from public.decision_drafts where submission = _submission;
	-- Last, since everything above asks about a paper still being reviewed.
	update public.submissions set stage = 'decided', offers_closed = true where id = _submission;
end;
$$;

alter function public.release_decision (uuid, integer, uuid[], jsonb) OWNER to "postgres";

revoke
execute on function public.release_decision (uuid, integer, uuid[], jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.release_decision (uuid, integer, uuid[], jsonb) to authenticated;

--------------------------------------
-- Reading
-- paper_decisions: what was decided about a paper, latest first. Who reads what:
--
-- * Its authors, and whoever edits it or assigns people to it, the letter and the reviews released with
--   it. Only editors are told who released it. Someone who recommends reads the same as authors, unless
--   they reviewed it too.
-- * Anyone else who submitted a review, the outcome, and the letter if the venue shared it. The other
--   reviews come from paper_reviews, by the same setting. Someone whose review was withheld, the
--   outcome alone.
-- * Nobody else, that there is one.
create or replace function public.paper_decisions (_submission uuid) returns table (
	id bigint,
	outcome public.decision_outcome,
	name text,
	letter text,
	revision_type text,
	revision_cost integer,
	due_at timestamp with time zone,
	decider uuid,
	released_at timestamp with time zone,
	reviews jsonb
) language sql security definer stable
set
	search_path='' as $$
	select d.id, d.outcome, d.name,
		case when w.full or w.letter then d.letter end,
		case when w.full or w.letter then t.name end,
		case when w.full or w.letter then d.revision_cost end,
		case when w.full or w.letter then d.due_at end,
		case when w.editor then d.decider end,
		d.created_at,
		case when w.full then public._reviews_for_authors(array(
			select x.version from public.released_reviews x where x.decision = d.id
		)) end
	from public.released_decisions d
	left join public.submission_types t on t.id = d.revision_type
	cross join (
		select public.isAuthor(_submission) as author,
			public._decision_part(_submission) = 'decides'
				or public._handles_paper(_submission, (select auth.uid()), null) as editor,
			public._decision_part(_submission) = 'recommends' as recommends
	) who
	left join lateral (
		select r.withheld from public._reviewed_paper(_submission) r where r.scholar = (select auth.uid())
	) mine on true
	cross join lateral (
		select who.author or who.editor or (coalesce(who.recommends, false) and mine.withheld is null) as full, who.editor and not who.author as editor,
			coalesce(not mine.withheld and d.reviewers_see <> 'outcome', false) as letter
	) w
	where d.submission = _submission and (w.full or mine.withheld is not null)
	order by d.id desc;
$$;

alter function public.paper_decisions (uuid) OWNER to "postgres";

revoke
execute on function public.paper_decisions (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_decisions (uuid) to authenticated;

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
		where s.hosted and s.status = 'reviewing' and s.stage in ('submitted', 'returned', 'checked', 'decided')
			and (s.venue = _venue or (_venue is null and exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			)))
	), handled as (
		select p.*, p.stage = 'checked' as reviewing, r.id as role, r.name as role_name, r.people_needed, r.priority
		from papers p
		join public.roles r on r.venueid = p.venue and r.priority > 0
		where p.stage in ('checked', 'decided')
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
		-- Not only of papers under review, and for their authors too: a question can come after a decision.
		select s.id, s.title, s.venue, s.created_at, 'unread', null, null, 0, sum(u.count)::integer
		from public.paper_conversations c
		join public.submissions s on s.id = c.submission and s.hosted
		cross join lateral (select public._unread_messages(c.id, (select auth.uid())) as count) u
		where u.count > 0
			and (s.venue = _venue or (_venue is null and ((select auth.uid()) = any (s.authors) or exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			))))
			and public._in_conversation(c.id, (select auth.uid())) and public._conversation_open(c.id)
		group by s.id
		union all
		select p.id, p.title, p.venue, p.created_at, 'recommended', x.role, x.role_name, 0, count(*)::integer
		from papers p
		join public.decision_recommendations x on x.submission = p.id
		where p.stage = 'checked' and public._decision_part(p.id) = 'decides'
		group by p.id, p.title, p.venue, p.created_at, x.role, x.role_name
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
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'unanswered', h.role, h.role_name, h.priority, (
			select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited' and i.reply_by < now()
		)::integer
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'past_due', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is null and a.due_at < now()
		)::integer
		from handled h where h.reviewing
		union all
		select h.id, h.title, h.venue, h.created_at, 'too_few', h.role, h.role_name, h.priority, h.people_needed - (
			(select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved)
			+ (select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited')
		)::integer
		from handled h
		-- Nobody can be invited until its authors pay, which the payment column says.
		where h.reviewing and not public._awaiting_payment(h.id)
	)
	select n.id, n.title, n.venue, n.need, n.role, n.role_name, n.count
	from needs n
	where n.count > 0
	order by n.created_at, n.id, n.priority,
		array_position(array['check', 'returned', 'unread', 'recommended', 'to_answer', 'more_time', 'unanswered', 'past_due', 'too_few'], n.need);
$$;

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
	delete from public.decision_drafts where writer = _scholar;
	update public.decision_recommendations set writer = null where writer = _scholar;
	update public.released_decisions set decider = null where decider = _scholar;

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

	-- What they wrote in conversations about papers stays, unsigned, and what they had read goes.
	update public.paper_messages set writer = null where writer = _scholar;
	update public.paper_conversations set reviewer = null where reviewer = _scholar;
	delete from public.paper_message_reads where scholar = _scholar;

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
		'decision_drafts', (select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb)
			from public.decision_drafts d where d.writer = _target and _target = _caller),
		'decision_recommendations', (select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb)
			from public.decision_recommendations r where r.writer = _target),
		'released_decisions', (select coalesce(jsonb_agg(to_jsonb(d) - 'decider' order by d.id), '[]'::jsonb)
			from public.released_decisions d where d.decider = _target),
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
		-- Not what others wrote back, which names them.
		'paper_messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'told' || jsonb_build_object('submission', c.submission) order by m.created_at), '[]'::jsonb)
			from public.paper_messages m join public.paper_conversations c on c.id = m.conversation where m.writer = _target),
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

insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('CallForVolunteers', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('DecisionToReviewer', true),
	('InviteAccepted', true),
	('MessageAmongEditors', true),
	('MessageAmongReviewers', true),
	('NewOffer', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionIDChanged', true),
	('SubmissionsNeedEditors', true),
	('SubmissionsReady', true),
	('ThanksPendingReview', true),
	('ThanksReceived', true),
	('ThanksShared', true),
	('TokensMinted', false),
	('TokensReceived', true),
	('TransactionApproved', true),
	('TransactionsPending', true),
	('UnmatchedNameJoined', true),
	('VenueApproved', true),
	('VenueDeactivated', true),
	('VolunteerDigest', true),
	('VolunteerPaused', false)
on conflict (key) do update set default_on = excluded.default_on;

insert into public.optional_emails (event, preference) values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('CallForVolunteers', 'CallForVolunteers'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('DecisionToReviewer', 'DecisionToReviewer'),
	('DiscussionOpened', 'MessageAmongReviewers'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionsNeedEditors'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionsNeedEditors'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionsPending', 'TransactionsPending'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueApproved', 'VenueApproved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueReactivated', 'VenueDeactivated'),
	('VolunteerDigest', 'VolunteerDigest'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update set preference = excluded.preference;

delete from public.optional_emails where event not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'DecisionToReviewer', 'DiscussionOpened', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerDigest', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'DecisionToReviewer', 'InviteAccepted', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionIDChanged', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerDigest', 'VolunteerPaused');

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
	('DecisionRecommended', 'DecisionRecommended'),
	('DecisionReleased', 'DecisionReleased'),
	('DecisionToClose', 'DecisionToClose'),
	('DecisionToReviewer', 'DecisionToReviewer'),
	('DiscussionOpened', 'DiscussionOpened'),
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteDeclined'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('MessageFromAuthors', 'MessageFromAuthors'),
	('MessageFromReviewer', 'MessageFromReviewer'),
	('MessageToAuthors', 'MessageToAuthors'),
	('MessageToReviewer', 'MessageToReviewer'),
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
	('ReviewNotNeeded', 'ReviewNotNeeded'),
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

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DecisionRecommended', 'DecisionReleased', 'DecisionToClose', 'DecisionToReviewer', 'DiscussionOpened', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'MessageFromAuthors', 'MessageFromReviewer', 'MessageToAuthors', 'MessageToReviewer', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewNotNeeded', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');
