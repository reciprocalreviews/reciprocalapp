--------------------------------------
-- Schema
--
-- What a venue that reviews papers here (#59) asks its authors when they submit, beyond the
-- fields every paper has: whether a study had ethics approval, which track it is for, or a
-- statement the authors must make.
create type public.submission_question_kind as enum('text', 'choice', 'statement');

alter type public.submission_question_kind OWNER to "postgres";

-- Who reads the answer once the paper is submitted: its editors, or everyone assigned to it.
create type public.submission_question_audience as enum('editors', 'assigned');

alter type public.submission_question_audience OWNER to "postgres";

create table if not exists public.submission_questions (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	kind public.submission_question_kind not null,
	-- The question, or the statement authors agree to
	prompt text not null constraint submission_questions_prompt_check check (char_length(btrim(prompt)) between 1 and 1000),
	-- The answers to choose from, for a choice only
	options text[] not null default '{}'::text[],
	-- Whether a paper can be submitted without an answer
	required boolean not null default true,
	audience public.submission_question_audience not null default 'editors',
	-- The presentation order; lower rank is shown first
	rank integer not null constraint submission_questions_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	constraint submission_questions_venue_rank_unique unique (venueid, rank),
	constraint submission_questions_options_check check (
		case
			when kind='choice' then cardinality(options) between 2 and 50
			and array_position(options, '') is null
			and array_position(options, null) is null
			and char_length(array_to_string(options, ''))<=5000
			else cardinality(options)=0
		end
	),
	-- A statement an author may skip is not a statement they made.
	constraint submission_questions_statement_check check (
		kind<>'statement'
		or required
	)
);

--------------------------------------
-- Security
alter table public.submission_questions OWNER to postgres;

alter table public.submission_questions ENABLE row LEVEL SECURITY;

revoke all on table public.submission_questions
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.submission_questions to authenticated;

-- Not venueid, which would move a question to another venue, nor kind, which would leave its
-- answers meaning something else.
grant
update (prompt, options, required, audience, rank) on table public.submission_questions to authenticated;

create policy "authenticated scholars can view submission questions" on public.submission_questions for
select
	to authenticated using (true);

create policy "only admins can create submission questions" on public.submission_questions for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update submission questions" on public.submission_questions
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete submission questions" on public.submission_questions for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table submission_questions;
