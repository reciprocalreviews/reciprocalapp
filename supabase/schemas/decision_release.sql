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

-- _may_write_decision: whether the caller can write about a paper now: a decision while it is under
-- review, or, for whoever decides, a correction to one already released. Not once its authors have
-- submitted a revision, which answers the decision they read.
create or replace function public._may_write_decision (_submission uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.submissions s
		cross join (select public._decision_part(_submission) as part) p
		where s.id = _submission and s.hosted and (
			(s.stage = 'checked' and s.status = 'reviewing' and p.part <> 'none')
			or (s.stage = 'decided' and p.part = 'decides'
				and not exists (select from public.submissions n where n.previous = s.id and n.hosted))
		)
	);
$$;

alter function public._may_write_decision (uuid) OWNER to "postgres";

revoke
execute on function public._may_write_decision (uuid)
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
	updated_at timestamp with time zone,
	-- Whether they can write now
	open boolean
) language sql security definer stable
set
	search_path='' as $$
	select p.part, d.decision, coalesce(d.letter, ''), coalesce(d.note, ''), coalesce(d.revision, 0), d.updated_at,
		public._may_write_decision(_submission)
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
	perform from public.submissions s where s.id = _submission for update;
	if not public._may_write_decision(_submission) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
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

-- _settled_by_decision: the work that releasing a decision accepts and pays for, of what the caller may
-- approve: reviews waiting for an answer, and recommendations by people who owe no review.
create or replace function public._settled_by_decision (_submission uuid) returns table (assignment uuid, work text) language sql security definer stable
set
	search_path='' as $$
	select a.id, case when public._awaits_answer(a.id) then 'review' else 'recommendation' end
	from public.assignments a
	join public.roles r on r.id = a.role
	where a.submission = _submission and a.approved and not a.completed and r.priority > 0
		and public.can_approve_assignment(_submission, r.id)
		and (public._awaits_answer(a.id) or (
			not public._owes_review(a.id) and exists (
				select from public.decision_recommendations x
				where x.submission = _submission and x.writer = a.scholar and x.role = a.role
			)
		));
$$;

alter function public._settled_by_decision (uuid) OWNER to "postgres";

revoke
execute on function public._settled_by_decision (uuid)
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
	warnings jsonb,
	-- Everyone's unfinished work that the caller may approve: whose, what it pays, or null if the venue
	-- hasn't said, and whether releasing accepts it as a 'review' or a 'recommendation', or neither
	work jsonb,
	-- What closing the paper out would pay its editors, or null if the caller can't
	editor_pay integer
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
		), (
			select coalesce(jsonb_agg(jsonb_build_object(
				'assignment', a.id, 'scholar', a.scholar, 'role_name', r.name, 'work', w.work,
				'amount', public._assignment_pay_excluding(a.id, l.leaving)
			) order by r.priority, r.name, a.id), '[]'::jsonb)
			from public.assignments a
			join public.roles r on r.id = a.role
			left join public._settled_by_decision(_submission) w on w.assignment = a.id
			cross join (select array(select x.id from public._leaves_on_decision(_submission) x) as leaving) l
			where a.submission = _submission and a.approved and not a.completed and r.priority > 0
				and a.id <> all (l.leaving) and public.can_approve_assignment(_submission, r.id)
		), (
			select sum(coalesce(public._assignment_pay(a.id), 0)) filter (where not a.completed)::integer
			from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission and a.approved and r.priority = 0
			having bool_or(a.scholar = (select auth.uid()))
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
-- _settle_decided: accept and pay for these assignments on a paper whose decision was just released.
-- All or none: if the venue is short of tokens, one mint is proposed for what is missing, nobody is
-- paid, and the work waits. 'unpriced' when the venue never said what one of them pays.
create or replace function public._settle_decided (
	_submission uuid,
	_seats uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_v public.venues;
	_total integer;
	_available integer;
	_mint uuid;
	_seat uuid;
	_paid jsonb;
	_payouts jsonb := '[]';
begin
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	if exists (select from unnest(_seats) x where public._assignment_pay(x) is null) then
		return jsonb_build_object('status', 'unpriced');
	end if;
	select coalesce(sum(public._assignment_pay(x)), 0) into _total from unnest(_seats) x;
	select count(*) into _available from public.tokens where venue = _v.id and currency = _v.currency;
	if _available < _total then
		insert into public.transactions (
			creator, from_scholar, from_venue, to_scholar, to_venue, tokens, currency, purpose, status
		) values (
			(select auth.uid()), null, null, null, _v.id,
			array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_total - _available]), _v.currency,
			replace(replace(replace(replace(
				_mint_purpose_template, '{amount}', _total::text), '{role}', 'reviewer'),
				'{title}', _s.title), '{shortfall}', (_total - _available)::text),
			'proposed'
		) returning id into _mint;
		return jsonb_build_object(
			'status', 'insufficient', 'shortfall', _total - _available, 'total_amount', _total,
			'mint_transaction_id', _mint, 'venue_id', _v.id, 'venue_title', _v.title,
			'currency_id', _v.currency, 'submission_id', _submission
		);
	end if;
	foreach _seat in array _seats loop
		perform public._accept_waiting(_seat);
		_paid := public.complete_assignment(_seat, _payment_purpose_template, _mint_purpose_template);
		if _paid ->> 'status' <> 'transferred' then
			raise exception 'Insufficient tokens to compensate this submission' using errcode = 'RR003';
		end if;
		_payouts := _payouts || jsonb_build_object(
			'transaction_id', _paid -> 'transaction_id', 'scholar_id', _paid -> 'scholar_id',
			'role_name', _paid -> 'role_name', 'amount', _paid -> 'amount'
		);
	end loop;
	return jsonb_build_object(
		'status', 'paid', 'total_amount', _total, 'payouts', _payouts,
		'venue_id', _v.id, 'currency_id', _v.currency, 'submission_id', _submission
	);
end;
$$;

alter function public._settle_decided (uuid, uuid[], text, text) OWNER to "postgres";

revoke
execute on function public._settle_decided (uuid, uuid[], text, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- _tell_editors_of_decision: tell a paper's editors what someone else did about a decision. Whoever
-- did it isn't told, and if they don't edit the paper, whoever handles it is.
create or replace function public._tell_editors_of_decision (_submission uuid, _event text) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if public._edits_submission(_submission) then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select distinct on (sc.id) _event, sc.id, null::uuid, v.id, sc.email, null, null,
			jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text)
		from public.submissions s
		join public.venues v on v.id = s.venue
		join public.assignments a on a.submission = s.id and a.approved
		join public.roles r on r.id = a.role and r.priority = 0
		join public.scholars sc on sc.id = a.scholar
		where s.id = _submission and a.scholar <> (select auth.uid())
			and sc.email is not null and not public._is_recused(s.id, a.scholar);
	else
		perform public._tell_handlers(_submission, _event);
	end if;
end;
$$;

alter function public._tell_editors_of_decision (uuid, text) OWNER to "postgres";

revoke
execute on function public._tell_editors_of_decision (uuid, text)
from
	public,
	anon,
	authenticated,
	service_role;

-- release_decision: send a paper's authors the decision the caller wrote, with the reviews they saw in
-- the preview. Reviewing stops at the same moment: whoever still owes a review is taken off the paper,
-- invitations are cancelled, and nothing about the reviews can change. Then the work that is left is
-- accepted and paid for, as far as the caller may approve it, or with `_close` the paper is closed out
-- by close_submission, whose `_pay` and `_remove` these are. Being short of tokens stops neither the
-- release nor anything but the payments; anything else wrong stops all of it. Returns what the payment
-- did, or a status of 'nothing'.
create or replace function public.release_decision (
	_submission uuid,
	_revision integer,
	_versions uuid[],
	_payment_purpose_template text,
	_mint_purpose_template text,
	_close boolean default false,
	_pay uuid[] default '{}',
	_remove uuid[] default '{}',
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_to_send record;
	_choice public.venue_decisions;
	_ready uuid[];
	_about jsonb;
	_id bigint;
	_seats uuid[];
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
		case when jsonb_typeof(_messages) = 'object' then _messages - 'AssignmentClosedUnpaid' else _messages end,
		array['DecisionReleased', 'DecisionToReviewer', 'ReviewNotNeeded', 'DecisionToClose'], _caller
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
	-- Whoever closes it out, when someone else decided and isn't closing it now.
	if not _close then
		perform public._tell_editors_of_decision(_submission, 'DecisionToClose');
	end if;
	perform public._use_messages(null, '{}', null);

	delete from public.assignments where id in (select l.id from public._leaves_on_decision(_submission) l);
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';
	delete from public.decision_drafts where submission = _submission;
	-- Last, since everything above asks about a paper still being reviewed.
	update public.submissions set stage = 'decided', offers_closed = true where id = _submission;

	if _close then
		-- Releasing never waits on what a venue has left to set up, and closing would refuse.
		if exists (
			select from public.assignments a
			join public.roles r on r.id = a.role
			where a.submission = _submission and a.approved and not a.completed
				and (r.priority = 0 or a.id = any (_pay))
				and public._assignment_pay_excluding(a.id, coalesce(_remove, '{}')) is null
		) then
			return jsonb_build_object('status', 'unpriced');
		end if;
		return public.close_submission(
			_submission, _pay, _remove, _payment_purpose_template, _mint_purpose_template,
			case when _messages ? 'AssignmentClosedUnpaid'
				then jsonb_build_object('AssignmentClosedUnpaid', _messages -> 'AssignmentClosedUnpaid')
				else '{}'::jsonb end
		);
	end if;
	_seats := array(select w.assignment from public._settled_by_decision(_submission) w order by 1);
	if _seats = '{}' then
		return jsonb_build_object('status', 'nothing');
	end if;
	return public._settle_decided(_submission, _seats, _payment_purpose_template, _mint_purpose_template);
end;
$$;

alter function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
) OWNER to "postgres";

revoke
execute on function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.release_decision (
	uuid,
	integer,
	uuid[],
	text,
	text,
	boolean,
	uuid[],
	uuid[],
	jsonb
) to authenticated;

-- correct_decision: replace the decision a paper's authors were last sent with the one the caller wrote,
-- and the reason in its note. Both stay on record, with the same reviews, and no payment changes.
-- `_previous` is the decision the caller read. A revision is due, and costs, as if decided now.
create or replace function public.correct_decision (
	_submission uuid,
	_revision integer,
	_previous bigint,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_last public.released_decisions;
	_to_send record;
	_choice public.venue_decisions;
	_about jsonb;
	_id bigint;
begin
	if public._decision_part(_submission) is distinct from 'decides' then
		raise exception 'You cannot decide about this paper' using errcode = '42501';
	end if;
	select * into _s from public.submissions where id = _submission for update;
	if _s.stage is distinct from 'decided' or not public._may_write_decision(_submission) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	select * into _v from public.venues where id = _s.venue;
	select * into _last from public.released_decisions d where d.submission = _submission order by d.id desc limit 1;
	if _last.id is distinct from _previous then
		raise exception 'This decision was already corrected' using errcode = 'RR106';
	end if;
	_to_send := public._decision_to_send(_submission, _revision);
	_choice := _to_send.choice;
	if (_to_send.draft).note = '' then
		raise exception 'Say why the decision is corrected' using errcode = 'RR107';
	end if;

	insert into public.released_decisions (
		submission, outcome, name, letter, reason, revision_type, revision_cost, due_at, reviewers_see, decider
	)
	select _submission, _choice.outcome, btrim(_choice.name), (_to_send.draft).letter, (_to_send.draft).note, t.id, t.submission_cost,
		(date_trunc('day', now() at time zone 'utc') + make_interval(days => _choice.due_days, hours => 23, mins => 59, secs => 59)) at time zone 'utc',
		_last.reviewers_see, _caller
	from (select) one
	left join public.submission_types t on t.id = _choice.revision_type and _choice.outcome = 'revise'
	returning id into _id;
	insert into public.released_reviews (decision, version)
	select _id, r.version from public.released_reviews r where r.decision = _last.id;

	_about := jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text);
	perform public._use_messages(
		_messages, array['DecisionCorrected', 'DecisionChanged', 'DecisionCorrectedByOther'], _caller
	);
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DecisionCorrected', sc.id, null, _v.id, sc.email, null, null, _about
	from public.scholars sc where sc.id = any (_s.authors) and sc.email is not null;
	-- Reviewers were told what was decided, so only if that changed.
	if (_last.outcome, _last.name) is distinct from (_choice.outcome, btrim(_choice.name)) then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select 'DecisionChanged', sc.id, null, _v.id, sc.email, null, null, _about || to_jsonb(btrim(_choice.name))
		from public._reviewed_paper(_submission) r
		join public.scholars sc on sc.id = r.scholar
		where sc.email is not null and sc.id <> _caller and public.notification_allowed(sc.id, 'DecisionChanged');
	end if;
	perform public._tell_editors_of_decision(_submission, 'DecisionCorrectedByOther');
	perform public._use_messages(null, '{}', null);

	delete from public.decision_drafts where submission = _submission;
end;
$$;

alter function public.correct_decision (uuid, integer, bigint, jsonb) OWNER to "postgres";

revoke
execute on function public.correct_decision (uuid, integer, bigint, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.correct_decision (uuid, integer, bigint, jsonb) to authenticated;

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
	-- Why it corrects the one before it
	reason text,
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
		case when w.full or w.letter then d.reason end,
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
