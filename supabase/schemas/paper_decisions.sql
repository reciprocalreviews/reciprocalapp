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
	-- Markdown to the editors, for a recommendation. For a correction, the reason authors are given.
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
	-- Markdown to the authors, when it corrects an earlier one: why. Payments never change.
	reason text default null constraint released_decisions_reason_check check (
		btrim(reason)<>''
		and char_length(reason)<=20000
	),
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
