-- Lets whoever answers for a reviewer's role accept a review, which pays for it, ask for improvements,
-- or withhold it from the paper's authors (#296).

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

alter table public.review_decisions OWNER to postgres;

alter table public.review_decisions ENABLE row LEVEL SECURITY;

revoke all on table public.review_decisions
from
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

-- They say how a review was answered.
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
	decided_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.role_name, r.form, r.draft, r.revision, r.updated_at,
		(select max(v.submitted_at) from public.review_versions v where v.review = r.id),
		r.assignment is not null and public._may_review(r.assignment),
		d.outcome, d.message, d.paid, d.created_at
	from public.reviews r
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
	role uuid,
	role_name text,
	version integer,
	submitted_at timestamp with time zone,
	-- [{question, kind, prompt, audience, answer}], in order
	answers jsonb,
	-- How it was answered, unless it is waiting for an answer
	outcome public.review_outcome,
	message text,
	paid boolean,
	decided_at timestamp with time zone,
	-- Whether its writer has declared a conflict, or become an author, since
	conflicted boolean
) language sql security definer stable
set
	search_path='' as $$
	select r.id, r.assignment, r.scholar, r.role, r.role_name, v.version, v.submitted_at, (
		select jsonb_agg(jsonb_build_object(
			'question', a.question, 'kind', a.kind, 'prompt', a.prompt, 'audience', a.audience, 'answer', a.answer
		) order by a.position)
		from public.review_answers a where a.version = v.id
	), d.outcome, d.message, d.paid, d.created_at, public._is_recused(_submission, r.scholar)
	from public.reviews r
	left join lateral public._review_decision(r.id) d on true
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

-- Functions
-- _review_to_answer: lock a review for whoever answers for its role, as they read it. The paper is
-- locked first, as submitting a review and closing the paper both do.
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
		where s.id = _r.submission and s.hosted and s.status = 'reviewing' and s.stage = 'checked'
	) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if _version is distinct from (select max(v.version) from public.review_versions v where v.review = _review) then
		raise exception 'This review was changed since you read it' using errcode = 'RR093';
	end if;
	return _r;
end;
$$;

alter function public._review_to_answer (uuid, integer) OWNER to "postgres";

revoke
execute on function public._review_to_answer (uuid, integer)
from
	public,
	anon,
	authenticated,
	service_role;

-- _decide_review: record an answer to a review as it stands. One that says the same as the last is
-- somebody else's having got there first.
create or replace function public._decide_review (
	_review uuid,
	_outcome public.review_outcome,
	_message text,
	_paid boolean
) returns bigint language plpgsql security definer
set
	search_path='' as $$
declare
	_id bigint;
begin
	if exists (select from public._review_decision(_review) d where d.outcome = _outcome) then
		raise exception 'This review was already answered' using errcode = 'RR093';
	end if;
	insert into public.review_decisions (review, version, outcome, message, paid, decider)
	select _review, v.id, _outcome, btrim(coalesce(_message, '')), _paid, (select auth.uid())
	from public.review_versions v where v.review = _review
	order by v.version desc limit 1
	returning id into _id;
	return _id;
end;
$$;

alter function public._decide_review (uuid, public.review_outcome, text, boolean) OWNER to "postgres";

revoke
execute on function public._decide_review (uuid, public.review_outcome, text, boolean)
from
	public,
	anon,
	authenticated,
	service_role;

-- _pay_for_review: pay whoever wrote a review through complete_assignment, and return what it does.
-- When the venue is short of tokens it proposes a mint and pays nobody, so the answer is taken back.
create or replace function public._pay_for_review (
	_assignment uuid,
	_decision bigint,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_requested timestamp with time zone;
	_paid jsonb;
begin
	select compensation_requested_at into _requested from public.assignments where id = _assignment for update;
	-- Someone whose review was withheld without pay has no approved seat, which paying them restores.
	update public.assignments set compensation_requested_at = now()
	where id = _assignment and not approved and compensation_requested_at is null;
	_paid := public.complete_assignment(_assignment, _payment_purpose_template, _mint_purpose_template);
	if _paid ->> 'status' <> 'transferred' then
		delete from public.review_decisions where id = _decision;
		update public.assignments set compensation_requested_at = _requested
		where id = _assignment and compensation_requested_at is distinct from _requested;
	end if;
	return _paid;
end;
$$;

alter function public._pay_for_review (uuid, bigint, text, text) OWNER to "postgres";

revoke
execute on function public._pay_for_review (uuid, bigint, text, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- accept_review: use a review, and pay for it unless that was already done. Returns what
-- complete_assignment does, or a status of 'recorded' when there was nothing to pay.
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
	_decision bigint := public._decide_review(_review, 'accepted', '', true);
begin
	if not exists (select from public.assignments a where a.id = _r.assignment and not a.completed) then
		return jsonb_build_object('status', 'recorded');
	end if;
	return public._pay_for_review(_r.assignment, _decision, _payment_purpose_template, _mint_purpose_template);
end;
$$;

alter function public.accept_review (uuid, integer, text, text) OWNER to "postgres";

revoke
execute on function public.accept_review (uuid, integer, text, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.accept_review (uuid, integer, text, text) to authenticated;

-- return_review: ask for a review to be improved, with what to improve and when it is due.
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

alter function public.return_review (
	uuid,
	integer,
	text,
	timestamp with time zone,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.return_review (
	uuid,
	integer,
	text,
	timestamp with time zone,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.return_review (
	uuid,
	integer,
	text,
	timestamp with time zone,
	jsonb
) to authenticated;

-- withhold_review: keep a review from the paper's authors, saying why, and whether it is paid for.
-- `_pay` must be given unless they were already paid, which stands, or the venue pays nobody. Without
-- pay their seat is given up, so it no longer holds the paper open. Returns what accept_review does.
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

alter function public.withhold_review (uuid, integer, text, text, text, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.withhold_review (uuid, integer, text, text, text, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.withhold_review (uuid, integer, text, text, text, boolean, jsonb) to authenticated;

-- review_history: every version of a review, the latest first, and how each was answered, for whoever
-- answers for its role. Its writer sees only their latest.
create or replace function public.review_history (_review uuid) returns table (
	version integer,
	submitted_at timestamp with time zone,
	answers jsonb,
	decisions jsonb
) language sql security definer stable
set
	search_path='' as $$
	select v.version, v.submitted_at, (
		select jsonb_agg(jsonb_build_object(
			'question', a.question, 'kind', a.kind, 'prompt', a.prompt, 'audience', a.audience, 'answer', a.answer
		) order by a.position)
		from public.review_answers a where a.version = v.id
	), (
		select coalesce(jsonb_agg(jsonb_build_object(
			'outcome', d.outcome, 'message', d.message, 'paid', d.paid, 'decider', d.decider, 'decided_at', d.created_at
		) order by d.id), '[]'::jsonb)
		from public.review_decisions d where d.version = v.id
	)
	from public.reviews r
	join public.review_versions v on v.review = r.id
	where r.id = _review and public.can_approve_assignment(r.submission, r.role)
	order by v.version desc;
$$;

alter function public.review_history (uuid) OWNER to "postgres";

revoke
execute on function public.review_history (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.review_history (uuid) to authenticated;

--------------------------------------
-- Someone who submitted a review stays on the paper until it is answered
-- review_awaits_answer: _awaits_answer, for the trigger below, which runs as whoever is making the
-- change. Tells only those who may already know.
create or replace function public.review_awaits_answer (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.assignments a
		where a.id = _assignment and public._awaits_answer(a.id)
			and (a.scholar = (select auth.uid()) or public.can_approve_assignment(a.submission, a.role))
	);
$$;

alter function public.review_awaits_answer (uuid) OWNER to "postgres";

revoke
execute on function public.review_awaits_answer (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.review_awaits_answer (uuid) to authenticated;

-- review_is_owed: _owes_review, likewise.
create or replace function public.review_is_owed (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.assignments a
		where a.id = _assignment and public._owes_review(a.id)
			and (a.scholar = (select auth.uid()) or public.can_approve_assignment(a.submission, a.role))
	);
$$;

alter function public.review_is_owed (uuid) OWNER to "postgres";

revoke
execute on function public.review_is_owed (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.review_is_owed (uuid) to authenticated;

-- A client can unassign someone, finish their work, or give up a seat of their own by changing the
-- row itself. The functions that do these check for themselves.
create or replace function public.keep_reviewer () returns trigger language plpgsql security invoker
set
	search_path='' as $$
begin
	if current_user = 'authenticated' and (
		tg_op = 'DELETE' or (new.approved, new.completed) is distinct from (old.approved, old.completed)
	) and public.review_awaits_answer(old.id) then
		raise exception 'Their review has to be accepted or withheld first' using errcode = 'RR094';
	end if;
	if current_user = 'authenticated' and tg_op = 'UPDATE' and new.completed and not old.completed
		and public.review_is_owed(old.id) then
		raise exception 'They have not submitted a review' using errcode = 'RR095';
	end if;
	return case when tg_op = 'DELETE' then old else new end;
end;
$$;

alter function public.keep_reviewer () OWNER to "postgres";

revoke
execute on function public.keep_reviewer ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger keep_reviewer
before update or delete on public.assignments for each row
execute function public.keep_reviewer ();

--------------------------------------
-- Someone whose review is waiting for an answer can't be paid some other way, taken off the paper, or
-- have it closed.
create or replace function public.complete_assignment (
	_assignment_id uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _assignment public.assignments;
    _role public.roles;
    _venue public.venues;
    _submission public.submissions;
    _amount integer;
    _available integer;
    _token_ids uuid[];
    _txn_id uuid;
    _mint_txn_id uuid;
    _shortfall integer;
    _mint_purpose text;
    _payment_purpose text;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    -- Locked, so a double click or a close racing a Complete pays once: the second call
    -- waits, then finds it completed.
    select * into _assignment from public.assignments where id = _assignment_id for update;
    if not found then
        raise exception 'Assignment not found';
    end if;
    if _assignment.completed then
        raise exception 'Assignment is already completed';
    end if;
    -- A claim is the one unapproved assignment that may be completed: the scholar has
    -- said the work is done, so approving it and paying for it are one decision, and the
    -- update below records both. That includes a declined claim, which is how an approver
    -- changes their mind -- approving clears the decline (enforce_assignment_updates).
    if not _assignment.approved and _assignment.compensation_requested_at is null then
        raise exception 'Assignment must be approved before it can be completed';
    end if;

    select * into _role from public.roles where id = _assignment.role;
    if not found then
        raise exception 'Role not found';
    end if;

    -- Authorize the caller against the single definition of the rule. The same
    -- three branches are asserted in TypeScript by canApproveAssignment.unit.ts
    -- and in SQL by atomic_crud_rpc.sql, over the same table of cases.
    if not public.can_approve_assignment(_assignment.submission, _assignment.role) then
        raise exception 'You are not authorized to compensate this assignment';
    end if;
    -- Paid for by accepting it, or by withholding it with pay (review_decisions.sql).
    if public._awaits_answer(_assignment_id) then
        raise exception 'Their review has to be accepted or withheld first' using errcode = 'RR094';
    end if;
    -- Where reviews are written here, the review is the work.
    if public._owes_review(_assignment_id) then
        raise exception 'They have not submitted a review' using errcode = 'RR095';
    end if;

    select * into _venue from public.venues where id = _assignment.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    select * into _submission from public.submissions where id = _assignment.submission;
    if not found then
        raise exception 'Submission not found';
    end if;

    _amount := public._assignment_pay(_assignment_id);
    if _amount is null then
        raise exception 'No compensation amount is configured for this role and submission type';
    end if;

    -- Substitute named placeholders in the localized purpose template.
    -- Supported placeholders: {role}, {title}, {amount}, {shortfall}.
    _payment_purpose := replace(
        replace(_payment_purpose_template, '{role}', _role.name),
        '{title}', _submission.title
    );

    -- How many tokens does the venue actually hold in this currency?
    select count(*) into _available from public.tokens
        where venue = _assignment.venue and currency = _venue.currency;

    if _available < _amount then
        _shortfall := _amount - _available;
        _mint_purpose := replace(
            replace(
                replace(
                    replace(_mint_purpose_template, '{amount}', _amount::text),
                    '{role}', _role.name
                ),
                '{title}', _submission.title
            ),
            '{shortfall}', _shortfall::text
        );

        -- Record a proposed mint so the minter has a pre-explained item to
        -- approve in the venue transactions page.
        insert into public.transactions (
            creator, from_scholar, from_venue, to_scholar, to_venue,
            tokens, currency, purpose, status
        ) values (
            _caller, null, null, null, _assignment.venue,
            array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
            _venue.currency, _mint_purpose, 'proposed'
        ) returning id into _mint_txn_id;

        return jsonb_build_object(
            'status', 'insufficient',
            'shortfall', _shortfall,
            'amount', _amount,
            'mint_transaction_id', _mint_txn_id,
            'venue_id', _assignment.venue,
            'venue_title', _venue.title,
            'currency_id', _venue.currency,
            'scholar_id', _assignment.scholar,
            'submission_id', _assignment.submission,
            'role_name', _role.name
        );
    end if;

    -- Attribute the payout to its transaction. Generated up front: the tokens
    -- move before the transaction row exists, and the token_events trigger reads
    -- app.txn at the moment of the write.
    _txn_id := gen_random_uuid();
    perform set_config('app.txn', _txn_id::text, true);

    -- Take the tokens under lock and reassign them to the scholar. The count
    -- above decided whether to propose a mint; this can still come up short if a
    -- concurrent payout holds the rows it counted, which RR003 reports as a
    -- retryable shortfall rather than paying out tokens the venue no longer has.
    _token_ids := public._move_tokens(
        _venue.currency, null, _assignment.venue, _assignment.scholar, null,
        _amount, 'Insufficient tokens to compensate this assignment'
    );

    -- Record the approved transaction.
    insert into public.transactions (
        id, creator, from_scholar, from_venue, to_scholar, to_venue,
        tokens, currency, purpose, status, submission
    ) values (
        _txn_id, _caller, null, _assignment.venue, _assignment.scholar, null,
        _token_ids, _venue.currency, _payment_purpose, 'approved', _assignment.submission
    );

    perform set_config('app.txn', '', true);

    -- Mark the assignment completed, approving a claim along the way.
    update public.assignments set approved = true, completed = true where id = _assignment_id;

    return jsonb_build_object(
        'status', 'transferred',
        'transaction_id', _txn_id,
        'amount', _amount,
        'role_name', _role.name,
        'venue_id', _assignment.venue,
        'scholar_id', _assignment.scholar,
        'submission_id', _assignment.submission
    );
end;
$function$;

create or replace function public.reviewers_agree () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if _caller is null
		or not public._invites_reviewers(new.submission)
		or (select r.priority from public.roles r where r.id = new.role) = 0
		or (tg_op = 'INSERT' and not new.approved and new.scholar = _caller)
		or (tg_op = 'UPDATE' and old.offer)
		or (new.approved and new.scholar = _caller and exists (
			select from public.review_invitations i
			where i.submission = new.submission and i.role = new.role and i.scholar = _caller
				and i.status = 'accepted'
		))
		-- Someone who reviewed it agreed to, though they gave up their seat when it was withheld.
		or (tg_op = 'UPDATE' and exists (
			select from public.reviews r
			join public.review_versions v on v.review = r.id
			where r.assignment = new.id and r.scholar = new.scholar
		)) then
		return new;
	end if;
	raise exception 'People are invited to review this submission, not assigned' using errcode = 'RR075';
end;
$$;

create or replace function public.remove_from_paper (_assignment uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot remove this assignment' using errcode = '42501';
	end if;
	if not _a.approved or _a.completed or not public._invites_reviewers(_a.submission)
		or (select r.priority from public.roles r where r.id = _a.role) = 0 then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	if public._awaits_answer(_assignment) then
		raise exception 'Their review has to be accepted or withheld first' using errcode = 'RR094';
	end if;
	perform public._use_messages(_messages, array['RemovedFromPaper'], (select auth.uid()));
	delete from public.assignments where id = _assignment;
	update public.review_invitations set status = 'cancelled'
	where submission = _a.submission and role = _a.role and scholar = _a.scholar and status = 'accepted';
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'RemovedFromPaper', sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(s.title, v.title, r.name)
	from public.scholars sc
	join public.submissions s on s.id = _a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _a.role
	where sc.id = _a.scholar and sc.email is not null and sc.id is distinct from (select auth.uid());
	perform public._use_messages(null, '{}', null);
end;
$$;

create or replace function public.confirm_assignment (_submission uuid, _conflicted boolean) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_role uuid;
begin
	perform from public.submissions s where s.id = _submission for update;
	select a.role into _role
	from public.assignments a
	join public.submissions s on s.id = a.submission
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.scholar = _caller and a.approved and not a.completed
		and a.confirmed_at is null and r.priority > 0 and s.hosted and s.status = 'reviewing'
		and not public._is_recused(_submission, _caller)
	order by r.priority limit 1;
	if not found then
		raise exception 'There is nothing to confirm' using errcode = 'RR070';
	end if;

	if _conflicted then
		insert into public.conflicts (submissionid, scholarid) values (_submission, _caller) on conflict do nothing;
		delete from public.assignments a
		using public.roles r
		where r.id = a.role and r.priority > 0 and a.submission = _submission and a.scholar = _caller and not a.completed
			-- What they reviewed in another role is for its editors to decide on.
			and not public._awaits_answer(a.id);
		perform public._tell_inviter(_submission, _role, null, 'ReviewerConflicted');
	else
		update public.assignments a set confirmed_at = now()
		where a.submission = _submission and a.scholar = _caller and a.approved and a.confirmed_at is null;
	end if;
end;
$$;

create or replace function public.close_submission (
	_submission_id uuid,
	_pay uuid[],
	_remove uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _submission public.submissions;
    _venue public.venues;
    _pay_ids uuid[] := coalesce(_pay, '{}');
    _remove_ids uuid[] := coalesce(_remove, '{}');
    _outstanding uuid[];
    _total_amount integer;
    _unpriced boolean;
    _available integer;
    _shortfall integer;
    _mint_txn_id uuid;
    _assignment record;
    _result jsonb;
    _payouts jsonb := '[]'::jsonb;
    _removed jsonb := '[]'::jsonb;
    _done jsonb;
    _emailed jsonb;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    -- Locked, so two closes racing each other (a bulk close and the editor's Mark done)
    -- run one after the other and the second finds it done instead of paying again.
    select * into _submission from public.submissions where id = _submission_id for update;
    if not found then
        raise exception 'Submission not found';
    end if;
    if _submission.status = 'done' then
        raise exception 'Submission is already done';
    end if;

    select * into _venue from public.venues where id = _submission.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    -- The same authorization as mark_submission_done, checked here too so a caller who
    -- could not close the submission learns nothing from the checks below.
    if not exists (
        select 1
        from public.assignments a
        join public.roles r on r.id = a.role
        where a.submission = _submission_id
          and a.scholar = _caller
          and a.approved
          and r.priority = 0
    ) then
        raise exception 'Only an approved editor (priority-0) can close this submission';
    end if;

    -- An editor seated on a submission they wrote or have a conflict with does not get to
    -- finish it, or to be paid for editing it.
    if public.is_recused(_submission_id) then
        raise exception 'You wrote this submission or have a conflict with it, so another editor must finish it'
            using errcode = '42501';
    end if;

    -- The outstanding assignments: mark_submission_done's blockers.
    select coalesce(array_agg(a.id), '{}') into _outstanding
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.submission = _submission_id
      and a.approved
      and not a.completed
      and r.priority > 0;

    -- A review is answered on its own terms, not by whether its writer is paid.
    if exists (select from unnest(_outstanding) as seat where public._awaits_answer(seat)) then
        raise exception 'A review has to be accepted or withheld first' using errcode = 'RR094';
    end if;

    if _pay_ids && _remove_ids then
        raise exception 'An assignment cannot be both paid and removed';
    end if;
    if not (
        (_pay_ids || _remove_ids) @> _outstanding
        and _outstanding @> (_pay_ids || _remove_ids)
        and cardinality(_pay_ids || _remove_ids) = cardinality(_outstanding)
    ) then
        raise exception 'The assignments to pay and remove must be exactly the outstanding ones; reload and try again';
    end if;
    -- Before the reserve is checked, so no mint is proposed for work that can't be paid for.
    if exists (select from unnest(_pay_ids) as seat where public._owes_review(seat)) then
        raise exception 'Someone being paid has not submitted a review' using errcode = 'RR095';
    end if;

    -- Everything this close pays: the assignments being paid, then the editors. _pay is a
    -- subset of the outstanding assignments, so every id in it is on this submission.
    -- Sized as if the seats being removed were already gone, since they are removed before
    -- anyone is paid: in a role whose holders share pay, a removed seat takes no share.
    select coalesce(sum(public._assignment_pay_excluding(a.id, _remove_ids)), 0),
        coalesce(bool_or(public._assignment_pay_excluding(a.id, _remove_ids) is null), false)
    into _total_amount, _unpriced
    from public.assignments a
    join public.roles r on r.id = a.role
    where a.id = any(_pay_ids)
       or (a.submission = _submission_id and a.approved and not a.completed and r.priority = 0);
    if _unpriced then
        raise exception 'No compensation amount is configured for one or more roles on this submission';
    end if;

    select count(*) into _available from public.tokens
        where venue = _submission.venue and currency = _venue.currency;

    if _available < _total_amount then
        _shortfall := _total_amount - _available;
        insert into public.transactions (
            creator, from_scholar, from_venue, to_scholar, to_venue,
            tokens, currency, purpose, status
        ) values (
            _caller, null, null, null, _submission.venue,
            array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
            _venue.currency,
            replace(
                replace(
                    replace(
                        replace(_mint_purpose_template, '{amount}', _total_amount::text),
                        '{role}', 'editor'
                    ),
                    '{title}', _submission.title
                ),
                '{shortfall}', _shortfall::text
            ),
            'proposed'
        ) returning id into _mint_txn_id;

        return jsonb_build_object(
            'status', 'insufficient',
            'shortfall', _shortfall,
            'total_amount', _total_amount,
            'mint_transaction_id', _mint_txn_id,
            'venue_id', _submission.venue,
            'venue_title', _venue.title,
            'currency_id', _venue.currency,
            'submission_id', _submission_id
        );
    end if;

    -- Remove first: an assignment the editor says was not done is not someone the
    -- approver may pay, and must not be left behind to block the status flip.
    -- Who was removed, and from what, travels back so the caller can tell each of them:
    -- losing pay for work they may believe they did is not something to learn by silence.
    for _assignment in
        select a.id, a.role, a.scholar, r.name as role_name
        from public.assignments a join public.roles r on r.id = a.role
        where a.id = any(_remove_ids)
    loop
        if not public.can_approve_assignment(_submission_id, _assignment.role) then
            raise exception 'You are not authorized to remove this assignment';
        end if;
        delete from public.assignments where id = _assignment.id;
        -- Told here, because once the seat is gone nothing shows that they had one, so
        -- send_venue_email could not tell whether the caller may write to them. Not of one's own
        -- seat. Null messages mean the caller tells them itself, as it did before #328.
        _emailed := '[]'::jsonb;
        if _messages is not null and _assignment.scholar <> _caller then
            perform public._use_messages(
                case when _messages ? 'AssignmentClosedUnpaid'
                    then jsonb_build_object('AssignmentClosedUnpaid', _messages -> 'AssignmentClosedUnpaid')
                    else '{}'::jsonb end,
                array['AssignmentClosedUnpaid'], _caller
            );
            select public.queue_email(
                'AssignmentClosedUnpaid',
                array[
                    coalesce(s.name, ''), coalesce(s.email, ''), _assignment.role_name,
                    coalesce(_submission.title, ''), _venue.title, coalesce(_venue.slug, _venue.id::text)
                ],
                array[_assignment.scholar], null, _submission.venue, null
            ) into _emailed
            from public.scholars s where s.id = _caller;
            perform public._use_messages(null, '{}', null);
        end if;
        _removed := _removed || jsonb_build_object(
            'scholar_id', _assignment.scholar,
            'role_name', _assignment.role_name,
            'emailed', _emailed
        );
    end loop;

    for _assignment in
        select a.id from public.assignments a where a.id = any(_pay_ids) order by a.id
    loop
        _result := public.complete_assignment(
            _assignment.id, _payment_purpose_template, _mint_purpose_template
        );
        if _result->>'status' <> 'transferred' then
            raise exception 'Insufficient tokens to compensate this submission'
                using errcode = 'RR003';
        end if;
        _payouts := _payouts || jsonb_build_object(
            'transaction_id', _result->'transaction_id',
            'scholar_id', _result->'scholar_id',
            'role_name', _result->'role_name',
            'amount', _result->'amount'
        );
    end loop;

    _done := public.mark_submission_done(
        _submission_id, _payment_purpose_template, _mint_purpose_template
    );
    if _done->>'status' <> 'completed' then
        raise exception 'Insufficient tokens to compensate this submission''s editors'
            using errcode = 'RR003';
    end if;

    return jsonb_build_object(
        'status', 'completed',
        'submission_id', _submission_id,
        'venue_id', _submission.venue,
        'currency_id', _venue.currency,
        'total_amount', _total_amount,
        'payouts', _payouts || coalesce(_done->'payouts', '[]'::jsonb),
        'removed', _removed
    );
end;
$function$;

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
		elsif exists (
			select from public.assignments a
			where a.submission = _s.id and a.approved and not a.completed and public._awaits_answer(a.id)
		) then
			_verdict := 'unanswered';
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

-- Answers are part of what is erased and exported.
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

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');
