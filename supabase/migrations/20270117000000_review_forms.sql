-- What a venue asks its reviewers: a form for each role (#296).
alter table only public.roles
add constraint "roles_id_venueid_unique" unique (id, venueid);

--------------------------------------
-- Schema
--
-- What a venue that reviews papers here (#59) asks its reviewers. Each role below the editors' has
-- one form, and a role with no questions has none. A review keeps a copy of the form as it was when
-- it was started, so nothing here changes a review already under way.
--
-- A scale is a set of labels in order, lowest first. There are no numeric scores: people use the
-- same numbers differently, so every rank has to say what it means.
create type public.review_question_kind as enum('text', 'scale', 'choice');

alter type public.review_question_kind OWNER to "postgres";

-- Who reads the answer: the paper's editors, its other reviewers too, or its authors as well, once
-- there is a decision.
create type public.review_audience as enum('editors', 'reviewers', 'authors');

alter type public.review_audience OWNER to "postgres";

-- Whether these can be told apart: none blank, and no two the same but for case or spacing.
create or replace function public._distinct_options (_options text[]) returns boolean language sql immutable
set
	search_path='' as $$
	select count(*) = count(distinct lower(btrim(o))) and count(*) filter (where btrim(coalesce(o, '')) = '') = 0
	from unnest(_options) as o;
$$;

alter function public._distinct_options (text[]) OWNER to "postgres";

revoke
execute on function public._distinct_options (text[])
from
	public,
	anon,
	service_role;

-- The check below runs as whoever is adding the question.
grant
execute on function public._distinct_options (text[]) to authenticated;

create table if not exists public.review_questions (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	roleid uuid not null,
	kind public.review_question_kind not null,
	prompt text not null constraint review_questions_prompt_check check (char_length(btrim(prompt)) between 1 and 1000),
	-- What a good answer covers, shown under the question
	help text not null default '' constraint review_questions_help_check check (char_length(help)<=2000),
	-- The answers to choose from. For a scale, from lowest to highest.
	options text[] not null default '{}'::text[],
	required boolean not null default true,
	word_limit integer default null,
	audience public.review_audience not null default 'editors',
	-- The submission types it is asked about. Empty is all of them, including any added later.
	submission_types uuid[] not null default '{}'::uuid[],
	-- The presentation order; lower rank is shown first
	rank integer not null constraint review_questions_rank_check check (rank>=0),
	created_at timestamp with time zone default now() not null,
	-- So that a question can't belong to one venue and a role of another's.
	constraint review_questions_role_fkey foreign key (roleid, venueid) references public.roles (id, venueid) on delete cascade,
	constraint review_questions_role_rank_unique unique (roleid, rank),
	constraint review_questions_options_check check (
		case
			when kind in ('scale', 'choice') then cardinality(options) between 2 and case
				when kind='scale' then 10
				else 50
			end
			and char_length(array_to_string(options, ''))<=5000
			and public._distinct_options (options)
			else cardinality(options)=0
		end
	),
	constraint review_questions_word_limit_check check (
		word_limit is null
		or (
			kind='text'
			and word_limit between 1 and 20000
		)
	)
);

create index review_questions_venue_index on public.review_questions using btree (venueid);

--------------------------------------
-- Security
alter table public.review_questions OWNER to postgres;

alter table public.review_questions ENABLE row LEVEL SECURITY;

revoke all on table public.review_questions
from
	anon,
	authenticated,
	service_role;

grant
select
,
	insert,
	delete on table public.review_questions to authenticated;

-- Not venueid or roleid, which would move a question to another form, nor kind, which would leave
-- its options meaning something else.
grant
update (
	prompt,
	help,
	options,
	required,
	word_limit,
	audience,
	submission_types,
	rank
) on table public.review_questions to authenticated;

create policy "authenticated scholars can view review questions" on public.review_questions for
select
	to authenticated using (true);

create policy "only admins can create review questions" on public.review_questions for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update review questions" on public.review_questions
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete review questions" on public.review_questions for DELETE to authenticated using (public.isAdmin (venueid));

alter publication supabase_realtime
add table review_questions;

--------------------------------------
-- Submission types
-- A question can only be limited to its own venue's types.
create or replace function public.check_review_question_types () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	new.submission_types := array(select distinct t from unnest(new.submission_types) as t order by t);
	if exists (
		select from unnest(new.submission_types) as t
		where not exists (select from public.submission_types s where s.id = t and s.venue = new.venueid)
	) then
		raise exception 'That submission type is not this venue''s' using errcode = 'RR087';
	end if;
	return new;
end;
$$;

alter function public.check_review_question_types () OWNER to "postgres";

revoke
execute on function public.check_review_question_types ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger check_review_question_types before insert
or
update of submission_types on public.review_questions for each row
execute function public.check_review_question_types ();

-- When a type goes, so do the questions asked only about it: with none left they would be asked
-- about every type.
create or replace function public.forget_submission_type () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	delete from public.review_questions
	where venueid = old.venue and submission_types = array[old.id];
	update public.review_questions set submission_types = array_remove(submission_types, old.id)
	where venueid = old.venue and old.id = any (submission_types);
	return old;
end;
$$;

alter function public.forget_submission_type () OWNER to "postgres";

revoke
execute on function public.forget_submission_type ()
from
	public,
	anon,
	authenticated,
	service_role;

-- Before, while the type is still there for the trigger above to find.
create trigger forget_submission_type before delete on public.submission_types for each row
execute function public.forget_submission_type ();

create or replace trigger review_questions_audit after insert or update or delete on public.review_questions for each row execute function public.log_audit_event ();
