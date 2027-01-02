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
