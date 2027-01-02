-- What a venue that reviews papers here can decide about them, and who decides (#298).
create type public.decision_part as enum('none', 'recommends', 'decides');

alter type public.decision_part OWNER to "postgres";

alter table public.roles
add column decision_part public.decision_part not null default 'none';

create type public.decision_sharing as enum('reviews', 'letter', 'outcome');

alter type public.decision_sharing OWNER to "postgres";

alter table public.venues
add column reviewers_see public.decision_sharing default 'reviews' not null;

grant
update (reviewers_see) on public.venues to authenticated;

alter table public.submission_types
add constraint submission_types_id_venue_unique unique (id, venue);

--------------------------------------
-- Schema
--
-- What a venue that reviews papers here (#59) can decide about one, and what it calls each decision.
-- Everything a decision does follows from its outcome, which never changes, so a venue can rename
-- "Major revisions" without breaking anything. A released decision keeps a copy of what it used, so
-- nothing here changes one already made.
--
-- desk_reject is rejecting a paper without review (reject_submission). A venue has exactly one.
create type public.decision_outcome as enum('accept', 'revise', 'reject', 'desk_reject');

alter type public.decision_outcome OWNER to "postgres";

create table if not exists public.venue_decisions (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	outcome public.decision_outcome not null,
	name text not null constraint venue_decisions_name_check check (char_length(btrim(name)) between 1 and 100),
	-- Markdown that the letter to a paper's authors starts from
	letter text not null default '' constraint venue_decisions_letter_check check (char_length(letter)<=20000),
	-- For a request to revise: the type of submission a revision is, which sets its price, and how
	-- many days authors have. Without a type it can't be used, and without days it has no due date.
	revision_type uuid default null,
	due_days integer default null constraint venue_decisions_due_days_check check (due_days between 1 and 730),
	-- The presentation order; lower rank is shown first. Rejecting without review isn't a choice among
	-- the others, so it has none.
	rank integer default null constraint venue_decisions_rank_check check (
		(rank is null)=(outcome='desk_reject')
		and rank>=0
	),
	created_at timestamp with time zone default now() not null,
	constraint venue_decisions_revise_check check (
		outcome='revise'
		or (
			revision_type is null
			and due_days is null
		)
	),
	-- So that a decision can't ask for another venue's type.
	constraint venue_decisions_revision_type_fkey foreign key (revision_type, venueid) references public.submission_types (id, venue) on delete set null (revision_type),
	constraint venue_decisions_rank_unique unique (venueid, rank)
);

create unique index venue_decisions_name_index on public.venue_decisions using btree (venueid, lower(btrim(name)));

create unique index venue_decisions_desk_reject_index on public.venue_decisions using btree (venueid)
where
	outcome='desk_reject';

create index venue_decisions_revision_type_index on public.venue_decisions using btree (revision_type);

--------------------------------------
-- Security
alter table public.venue_decisions OWNER to postgres;

alter table public.venue_decisions ENABLE row LEVEL SECURITY;

revoke all on table public.venue_decisions
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.venue_decisions to authenticated;

-- Not outcome, which would change what an existing choice does.
grant
update (name, letter, revision_type, due_days, rank) on table public.venue_decisions to authenticated;

create policy "authenticated scholars can view decisions" on public.venue_decisions for
select
	to authenticated using (true);

-- A venue starts with the one for rejecting without review, and can neither add another nor lose it.
create policy "only admins can create decisions" on public.venue_decisions for INSERT to authenticated
with
	check (
		public.isAdmin (venueid)
		and outcome<>'desk_reject'
		and exists (
			select
			from
				public.venues v
			where
				v.id=venueid
				and v.hosting_enabled
		)
	);

create policy "only admins can update decisions" on public.venue_decisions
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete decisions" on public.venue_decisions for DELETE to authenticated using (
	public.isAdmin (venueid)
	and outcome<>'desk_reject'
);

alter publication supabase_realtime
add table venue_decisions;

--------------------------------------
-- Starting
-- What a venue has to choose from when a steward first lets it review papers here. Its admins can
-- change all of it. The revisions ask for its one revision type, if there is exactly one.
create or replace function public._start_decisions (_venue uuid) returns void language sql security definer
set
	search_path='' as $$
	insert into public.venue_decisions (venueid, outcome, name, letter, revision_type, due_days, rank)
	select _venue, d.outcome::public.decision_outcome, d.name, d.letter,
		case when d.outcome = 'revise' then (
			select min(t.id::text)::uuid from public.submission_types t
			where t.venue = _venue and t.revision_of is not null
			having count(*) = 1
		) end,
		d.due_days, d.rank
	from (values
		('accept', 'Accept', 'Thank you for your submission. We have decided to accept it. The reviews are below.', null::integer, 0),
		('revise', 'Minor revisions', 'Thank you for your submission. We would like to accept it after some small changes. Please read the reviews below, revise your paper, and explain what you changed in your response.', 30, 1),
		('revise', 'Major revisions', 'Thank you for your submission. It needs substantial changes before we can decide whether to accept it. Please read the reviews below, revise your paper, and explain what you changed in your response.', 90, 2),
		('reject', 'Reject', 'Thank you for your submission. We have decided not to accept it. We hope that the reviews below help you with this work.', null, 3),
		-- No letter: its authors get no reviews, so an editor has to say why.
		('desk_reject', 'Rejected without review', '', null, null)
	) as d (outcome, name, letter, due_days, rank)
	where not exists (select from public.venue_decisions x where x.venueid = _venue);
$$;

alter function public._start_decisions (uuid) OWNER to "postgres";

revoke
execute on function public._start_decisions (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public.start_decisions () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	perform public._start_decisions(new.id);
	return null;
end;
$$;

alter function public.start_decisions () OWNER to "postgres";

revoke
execute on function public.start_decisions ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger start_decisions
after insert or update of hosting_enabled on public.venues for each row when (new.hosting_enabled)
execute function public.start_decisions ();

create or replace trigger venue_decisions_audit after insert or update or delete on public.venue_decisions for each row execute function public.log_audit_event ();

-- Venues that could already review papers here.
select public._start_decisions(id) from public.venues where hosting_enabled;

-- Rejecting a paper without review records what the venue calls it.
alter table public.submission_letters
add column name text default null;

drop function public.paper_letters (uuid);

-- The letters about a paper, latest first, for its authors and the people editing it. Only the
-- latter learn who wrote one.
create or replace function public.paper_letters (_submission uuid) returns table (
	id uuid,
	kind public.submission_letter_kind,
	name text,
	body text,
	writer uuid,
	created_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.kind, l.name, l.body, case when e.edits then l.writer end, l.created_at
	from public.submission_letters l
	cross join (select public._edits_submission(_submission) as edits) e
	where l.submission = _submission and (e.edits or public.isAuthor(_submission))
	order by l.created_at desc;
$$;

alter function public.paper_letters (uuid) OWNER to "postgres";

revoke
execute on function public.paper_letters (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_letters (uuid) to authenticated;

create or replace function public.reject_submission (
	_submission uuid,
	_letter text,
	_refund public.desk_reject_refund,
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_keep integer;
	_paid jsonb;
	_back jsonb;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was rejected without review.';
	_result jsonb;
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can reject it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'returned', 'checked']::public.submission_stage[]);
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	-- Locked, so an assignment or a payment under way either counts or is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.approved or a.completed) and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Rejecting a paper needs a letter to its authors' using errcode = 'RR051';
	end if;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) is null
	) then
		raise exception 'The venue has not set what this paper''s editor is paid' using errcode = 'RR073';
	end if;

	_keep := case coalesce(_refund, _v.desk_reject_refund)
		when 'full' then 0
		when 'none' then 2147483647
		else public._editors_pay(_submission)
	end;
	select coalesce(jsonb_object_agg(k.scholar, k.paid), '{}'::jsonb) into _paid
	from (select x.scholar, sum(x.paid) as paid from public._kept_shares(_submission, _keep) x group by x.scholar) k;

	insert into public.submission_letters (submission, kind, name, body, writer)
	values (
		_submission, 'rejected',
		(select btrim(d.name) from public.venue_decisions d where d.venueid = _v.id and d.outcome = 'desk_reject'),
		btrim(_letter, E' \t\n\r'), _caller
	);
	update public.submissions set stage = 'rejected', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	_purpose := 'Refund for rejected submission ' || _s.externalid;
	begin
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, true, _keep);
		_tokens := 'returned';
	exception when sqlstate 'RR003' then
		perform set_config('app.txn', '', true);
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, false, _keep);
		_tokens := 'waiting';
	end;
	if _paid = '{}'::jsonb then
		_tokens := 'none';
	elsif not exists (select from jsonb_each_text(_back) b where b.value::integer > 0) then
		_tokens := 'kept';
	end if;

	if _tokens = 'waiting' then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
			jsonb_build_array(_s.externalid, _v.title, coalesce(_v.slug, _v.id::text))
		from public.scholars sc
		where sc.id = any (_v.admins) and sc.email is not null
			and (sc.id = any (_s.authors) or not public._is_recused(_submission, sc.id));
	end if;
	perform public._use_messages(_messages, array['PaperRejected'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'PaperRejected', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text,
			case when _tokens = 'returned' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			case when _tokens = 'waiting' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			coalesce(nullif(((_paid ->> sc.id::text)::integer - (_back ->> sc.id::text)::integer)::text, '0'), '')
		)
	from public.scholars sc
	where sc.id = any (_s.authors) and sc.email is not null;
	perform public._use_messages(null, '{}', null);
	-- Whoever was handling it, when someone else rejected it.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'PaperRejectedByOther', sc.id, null::uuid, _v.id, sc.email, null, null,
		jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text)
	from public.assignments a
	join public.roles r on r.id = a.role
	join public.scholars sc on sc.id = a.scholar
	where a.submission = _submission and a.approved and r.priority = 0 and a.scholar <> _caller
		and sc.email is not null and not public._is_recused(_submission, a.scholar);

	if _tokens = 'waiting' and exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) > 0
	) then
		_result := jsonb_build_object('status', 'waiting');
	else
		_result := public._finish_submission(_submission, _caller, _payment_purpose_template, _mint_purpose_template);
	end if;
	return _result || jsonb_build_object('tokens', _tokens);
end;
$$;
