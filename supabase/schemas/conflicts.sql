--------------------------------------
-- Schema
create table if not exists public.conflicts (
	-- The submission on for which there is a conflict
	submissionid uuid not null references submissions (id),
	-- The scholar for which there is a conflict
	scholarid uuid not null references scholars (id),
	-- The reason for the conflict
	reason text default ''::text not null,
	-- The primary key is joint
	constraint conflicts_pkey primary key (submissionid, scholarid)
);

alter table public.conflicts OWNER to "postgres";

grant all on table public.conflicts to "anon";

grant all on table public.conflicts to "authenticated";

grant all on table public.conflicts to "service_role";

--------------------------------------
-- Security
alter table public.conflicts ENABLE row LEVEL SECURITY;

-- Who may read the conflicts on a submission, other than the scholar each one names: the
-- people who assign work on it, and only those with no stake in it themselves. A conflict
-- says who was asked or about to be asked, and its reason can say why, so it is as private
-- as the assignment it prevents. It was readable by every signed-in scholar.
--
-- SECURITY DEFINER because the seated-approver branch reads public.assignments, which the
-- caller may see only through can_approve_assignment.
create or replace function public.can_see_conflicts (_submission uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select not public.is_recused(_submission) and exists (
		select 1
		from public.submissions s
		where s.id = _submission
			and (
				public.isAdmin(s.venue)
				or public.isPriorityZero(s.venue)
				-- Whoever is seated on this submission in a role that approves another.
				or exists (
					select 1
					from public.assignments a
					join public.roles approved_role on approved_role.approver = a.role
					where a.submission = _submission
						and a.scholar = (select auth.uid())
						and a.approved
				)
			)
	);
$$;

alter function public.can_see_conflicts (uuid) OWNER to "postgres";

revoke
execute on function public.can_see_conflicts (uuid)
from
	public,
	anon;

grant
execute on function public.can_see_conflicts (uuid) to authenticated;

create policy "scholars see their own conflicts, and assigners a submission's" on public.conflicts for
select
	to authenticated using (
		scholarid=(
			select
				auth.uid ()
		)
		or public.can_see_conflicts (submissionid)
	);

create policy "admins and volunteers can create conflicts" on "public"."conflicts" as permissive for insert to authenticated
with
	check (
		(
			-- An admin records a conflict for anyone, except on a submission the admin
			-- wrote or has a conflict with: that would be choosing their own reviewers by
			-- elimination.
			(
				public.isadmin (
					(
						select
							submissions.venue
						from
							public.submissions
						where
							(submissions.id=conflicts.submissionid)
					)
				)
				and not public.is_recused (conflicts.submissionid)
			)
			-- A volunteer declares their own conflicts, never someone else's. Declaring one
			-- also steps a seated editor down (see _hand_off_editor_on_conflict), so a
			-- conflict recorded in somebody else's name would unseat them.
			or (
				conflicts.scholarid=(
					select
						auth.uid ()
				)
				and exists (
					select
						volunteers.id,
						volunteers.scholarid,
						volunteers.roleid,
						volunteers.created_at,
						volunteers.expertise,
						volunteers.active,
						volunteers.accepted
					from
						public.volunteers
					where
						(
							(volunteers.scholarid=conflicts.scholarid)
							and (
								volunteers.roleid in (
									select
										roles.id
									from
										public.roles
									where
										(
											roles.venueid=(
												select
													submissions.venue
												from
													public.submissions
												where
													(submissions.id=conflicts.submissionid)
											)
										)
								)
							)
						)
				)
			)
		)
	);

create policy "admins can update conflicts" on public.conflicts
for update
	to authenticated using (
		public.isAdmin (
			(
				select
					submissions.venue
				from
					public.submissions
				where
					(submissions.id=conflicts.submissionid)
			)
		)
		and not public.is_recused (conflicts.submissionid)
	);

-- Not an admin's own conflict, and not one on a submission they wrote: withdrawing it
-- would hand back the access it took away.
create policy "admins can delete conflicts" on public.conflicts for DELETE to authenticated using (
	(
		(
			public.isAdmin (
				(
					select
						submissions.venue
					from
						public.submissions
					where
						(submissions.id=conflicts.submissionid)
				)
			)
			and not public.is_recused (conflicts.submissionid)
		)
	)
);

--------------------------------------
-- Triggers
-- _hand_off_editor: step a submission's seated editor down because they are now recused from it,
-- having declared a conflict or turned out to be one of its authors, and hand the submission to
-- whoever public._choose_editor names in their place: the default editor, or the only other
-- editor who could take it. When nobody can, the venue's editors are told it needs one. Returns
-- the role they held, or null when they were not its editor.
--
-- In the database rather than the client so it holds however someone comes to be recused, and
-- because they can no longer read the submission's assignments to learn who replaced them; that
-- is also why the emails below are unattributed (sender null).
--
-- A done submission is left alone: its editor has been paid, and the seat is part of that
-- record. Before done no priority-0 seat has been paid (mark_submission_done pays and closes in
-- one step), so removing one forfeits nothing.
create or replace function public._hand_off_editor (_submission_id uuid, _scholar uuid) returns text language plpgsql security definer
set
	search_path='' as $$
declare
	_submission record;
	_removed integer;
	_role_name text;
	_editor uuid;
	_editor_role uuid;
begin
	select s.id, s.venue, s.title, s.authors, s.status, v.title as venue_title, coalesce(v.slug, v.id::text) as venue_path, v.admins
	into _submission
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = _submission_id;

	if _submission.id is null or _submission.status = 'done' then
		return null;
	end if;

	with gone as (
		delete from public.assignments a
		using public.roles r
		where a.submission = _submission_id
			and a.scholar = _scholar
			and r.id = a.role
			and r.priority = 0
			and a.approved
			and not a.completed
		returning r.name
	)
	select count(*), max(gone.name) into _removed, _role_name from gone;

	if _removed = 0 then
		return null;
	end if;

	-- What recuses them is already recorded, so the departing editor is not eligible.
	select ce.scholar, ce.role into _editor, _editor_role
	from public._choose_editor(_submission.venue, _submission.authors, _submission.id) ce;

	if _editor is not null then
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_submission.venue, _submission.id, _editor, _editor_role, false, true);

		-- Consequential: an assignment, so never silenced.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionHandedOff',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.id = _editor and sc.email is not null;
	else
		-- Everyone who could take it on: the venue's editors and admins, except the editor who
		-- stepped down, the authors, and anyone else conflicted with it.
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'SubmissionEditorConflicted',
			sc.id,
			null,
			_submission.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(_submission.title), ''), 'a submission'),
				coalesce(nullif(btrim(_submission.venue_title), ''), 'a venue'),
				_submission.venue_path,
				_submission.id::text
			)
		from public.scholars sc
		where sc.email is not null
			and sc.id in (
				select v.scholarid
				from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _submission.venue and r.priority = 0
					and v.active and v.accepted = 'accepted'
				union
				select unnest(_submission.admins)
			)
			and sc.id <> _scholar
			and not (sc.id = any(_submission.authors))
			and not exists (
				select 1 from public.conflicts c
				where c.submissionid = _submission.id and c.scholarid = sc.id
			)
			and public.notification_allowed(sc.id, 'SubmissionEditorConflicted');
	end if;

	return coalesce(nullif(btrim(_role_name), ''), 'editor');
end;
$$;

alter function public._hand_off_editor (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._hand_off_editor (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- A conflict declared by a submission's seated editor steps them down from it.
create or replace function public._hand_off_editor_on_conflict () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_role_name text := public._hand_off_editor(new.submissionid, new.scholarid);
	_caller uuid := (select auth.uid());
begin
	-- An admin who records an editor's conflict for them removed them from the submission, and
	-- the editor is told so, as when an admin removes anyone.
	if _role_name is not null and _caller is not null and _caller <> new.scholarid then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select
			'AssignmentRemoved',
			sc.id,
			null,
			s.venue,
			sc.email,
			null,
			null,
			jsonb_build_array(
				coalesce(nullif(btrim(caller.name), ''), 'A venue admin'),
				coalesce(caller.email, ''),
				_role_name,
				coalesce(v.slug, v.id::text),
				s.id::text
			)
		from public.scholars sc
		join public.submissions s on s.id = new.submissionid
		join public.venues v on v.id = s.venue
		left join public.scholars caller on caller.id = _caller
		where sc.id = new.scholarid and sc.email is not null;
	end if;

	return new;
end;
$$;

alter function public._hand_off_editor_on_conflict () OWNER to "postgres";

revoke
execute on function public._hand_off_editor_on_conflict ()
from
	public,
	anon,
	authenticated;

create trigger hand_off_editor_on_conflict
after insert on public.conflicts for each row
execute function public._hand_off_editor_on_conflict ();

alter publication supabase_realtime
add table conflicts;
