-- Answering a review of a paper reviewed here (#59, #296): accepting it, which pays the reviewer,
-- asking for improvements, or withholding it from the paper's authors. The table is in reviews.sql.
--------------------------------------
-- Functions
-- _review_to_answer: lock a review for whoever answers for its role, as they read it. The paper is
-- locked first, as submitting a review and closing the paper both do. Once a decision is released the
-- only answer left is to accept one that is waiting, which pays for it.
-- A review waiting when its paper is withdrawn can still be accepted or withheld, so that its writer
-- is paid, or not, and the paper can be closed.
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
		where s.id = _r.submission and s.hosted and s.status = 'reviewing' and s.stage in ('checked', 'decided', 'withdrawn')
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

-- _accept_waiting: accept the review behind an assignment, if one is waiting, without paying for it.
create or replace function public._accept_waiting (_assignment uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if public._awaits_answer(_assignment) then
		perform public._decide_review(r.id, 'accepted', '', true) from public.reviews r where r.assignment = _assignment;
	end if;
end;
$$;

alter function public._accept_waiting (uuid) OWNER to "postgres";

revoke
execute on function public._accept_waiting (uuid)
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
