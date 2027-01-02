--------------------------------------
-- Schema
-- Who may see a role's volunteers when the viewer cannot staff the role. Three
-- values rather than a boolean because "nobody" and "whoever has earned it" are
-- different venue policies: a public roster is a credential, and listing someone
-- who has only ever signed up hands them one they have not earned, while listing
-- nobody also hides the people who did the work.
create type public.volunteer_visibility as enum('all', 'completed', 'none');

alter type public.volunteer_visibility OWNER to postgres;

-- What someone in a role does about the decision on a paper reviewed here (#298): nothing, recommend
-- one to its editor, or make it themselves.
create type public.decision_part as enum('none', 'recommends', 'decides');

alter type public.decision_part OWNER to "postgres";

create table if not exists public.roles (
	-- The unique id of the role
	id uuid default gen_random_uuid() not null,
	-- The ID of the venue
	venueid uuid not null,
	-- The name of the role
	name text default ''::text not null,
	-- The rich text description of the role
	description text default ''::text not null,
	-- Whether the role is invite only. If true, only role approvers can invite scholars to the role.
	invited boolean not null,
	-- Whether the role takes offers. If true, scholars can volunteer for submissions with the role.
	takes_offers boolean default false not null,
	-- The role that can approve assignments to this role
	approver uuid,
	-- The presentation order of the role, lower is more important
	priority integer default 0 not null,
	-- Whether authors are visible to scholars assigned to a submission
	anonymous_authors boolean default true not null,
	-- The number of assignments after which volunteering should be turned off. Null for no limit.
	desired_assignments integer not null default 1,
	-- The most submissions each volunteer may volunteer for in this role at once, so they
	-- volunteer for the ones they are most qualified to review. A fixed number rather than a
	-- share of the submissions, since few people review more than a handful; a program
	-- committee sizes it to its submission count. Null for no limit. See
	-- public._offer_limit.
	max_offers integer default 5,
	-- Whether holders of this role on one submission share its compensation rather than each
	-- earning it in full: guest editors who split one editorial duty, say. See
	-- public._assignment_pay.
	shares_compensation boolean not null default false,
	-- How many days someone in this role usually has to review a paper reviewed here. Whoever
	-- invites them can choose another date.
	due_days integer not null default 28,
	-- How many people a paper reviewed here needs in this role, below which its editors are told. Zero
	-- for a role that a paper can go without.
	people_needed integer not null default 1,
	-- Meaningless for the venue's priority-0 role, which always decides.
	decision_part public.decision_part not null default 'none',
	-- Who may see this role's volunteers, when the viewer neither holds the record
	-- nor staffs the role. Inert in two cases, both of them status a person cannot
	-- award themselves: an invite-only role, where the invitation IS the vetting,
	-- and the venue's priority-0 editor role, which is the venue's public face and
	-- whose roster the notification fan-out resolves by reading this table.
	volunteer_visibility public.volunteer_visibility default 'all'::public.volunteer_visibility not null
);

alter table only public.roles
add constraint "roles_pkey" primary key (id);

-- For a reference that a role be the same venue's (review_questions.sql).
alter table only public.roles
add constraint "roles_id_venueid_unique" unique (id, venueid);

alter table only public.roles
add constraint "roles_max_offers_check" check (
	max_offers is null
	or max_offers>=1
);

alter table only public.roles
add constraint "roles_due_days_check" check (due_days between 1 and 365);

alter table only public.roles
add constraint "roles_people_needed_check" check (people_needed between 0 and 20);

alter table only public.roles
add constraint "roles_approver_fkey" foreign KEY ("approver") references public.roles (id) on delete set null;

alter table only public.roles
add constraint "roles_venueid_fkey" foreign KEY ("venueid") references public.venues (id) on delete cascade;

create index roles_venue_index on public.roles using btree (venueid);

--------------------------------------
-- Functions
-- Create a role at the bottom of a venue's priority order.
--
-- Priority is not merely presentation. Zero is what public.isPriorityZero(),
-- public.can_approve_assignment(), the submissions author-list lock and
-- public.mark_submission_done() all check when deciding who acts as an editor. Because
-- the column defaults to 0, a plain insert made every role an admin created an editor
-- role, and left several of them claiming to be the venue's first. Taking max + 1 here
-- keeps priorities unique within a venue and keeps that authority where an admin put it.
-- A venue's first role still lands at 0, so proposal approval's default Editor is
-- unaffected.
--
-- security invoker, so the "only admins can create venue roles" policy below remains the
-- only authorization check. The advisory lock is what makes max + 1 safe: two admins
-- adding a role to the same venue at once would otherwise both read the same maximum.
create or replace function public.create_role (
	_venue uuid,
	_name text,
	_description text default ''
) returns public.roles language plpgsql security invoker
set
	"search_path" to '' as $$
declare
	_role public.roles;
begin
	perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(_venue::text, 0));

	insert into public.roles (venueid, invited, name, description, priority)
	values (
		_venue, true, _name, _description,
		coalesce((select max(priority) + 1 from public.roles where venueid = _venue), 0)
	)
	returning * into _role;

	return _role;
end;
$$;

alter function public.create_role (uuid, text, text) OWNER to postgres;

grant all on FUNCTION public.create_role (uuid, text, text) to authenticated;

--------------------------------------
-- Security
alter table public.roles OWNER to "postgres";

alter table public.roles ENABLE row LEVEL SECURITY;

create policy "anyone can view roles" on public.roles for
select
	to authenticated,
	anon using (true);

create policy "only admins can create venue roles" on public.roles for INSERT to authenticated
with
	check (public.isAdmin (venueid));

create policy "only admins can update roles" on public.roles
for update
	to authenticated using (public.isAdmin (venueid));

create policy "only admins can delete roles" on public.roles for DELETE to authenticated using (public.isAdmin (venueid));

grant all on table public.roles to "anon";

grant all on table public.roles to "authenticated";

grant all on table public.roles to "service_role";

alter publication supabase_realtime
add table roles;
