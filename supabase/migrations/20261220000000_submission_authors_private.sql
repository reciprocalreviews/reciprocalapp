-- Make who wrote a submission private to the people anonymous review allows (#254).
--
-- A scholar's profile listed their submissions to anyone who opened it, and the submissions
-- SELECT policy lets a venue's admins and volunteers read its submissions, so every reviewer
-- who looked learned which papers were theirs. The interface already hid the author list by
-- role (roles.anonymous_authors), but the database handed it to every reader of the row, so
-- hiding it there left it one crafted query away. Clients may now neither select nor filter
-- by `authors`, `payments` or `transactions`; they read them through submission_authors,
-- gated by can_see_submission_authors, and their own submissions through my_submissions.

-- Who wrote a submission is the secret anonymous review keeps (#254), so `authors`, and the
-- `payments` and `transactions` aligned with it, are not selectable by clients at all (see
-- the column grants in submissions.sql). Row-level security cannot hide a column, and the
-- submissions SELECT policy has to admit a venue's volunteers and reviewers to the row so
-- they can decide what to review. Hiding the author list in the interface left it one
-- crafted query away: any of them could read it, or filter by it.
--
-- This is the one rule for who may read those columns: an author; a venue admin; an accepted
-- holder of the venue's top-priority role, who staffs its submissions, closes them, and
-- already holds the manuscript ID that leads to the authors in the venue's own reviewing
-- system; and an approved assignee none of whose roles on the submission hide the authors.
-- A volunteer deciding what to offer on, and a reviewer in an anonymous role, are none of
-- these.
create or replace function public.can_see_submission_authors (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select 1
		from public.submissions s
		where s.id = _submission
			and (
				(select auth.uid ()) = any (s.authors)
				or exists (
					select 1 from public.venues v
					where v.id = s.venue and (select auth.uid ()) = any (v.admins)
				)
				or public.isPriorityZero (s.venue)
				or (
					exists (
						select 1 from public.assignments a
						where a.submission = s.id and a.scholar = (select auth.uid ()) and a.approved
					)
					and not exists (
						select 1
						from public.assignments a
						join public.roles r on r.id = a.role
						where a.submission = s.id
							and a.scholar = (select auth.uid ())
							and a.approved
							and r.anonymous_authors
					)
				)
			)
	);
$$;

alter function public.can_see_submission_authors (uuid) OWNER to "postgres";

revoke
execute on function public.can_see_submission_authors (uuid)
from
	public,
	anon;

grant
execute on function public.can_see_submission_authors (uuid) to authenticated;

-- The private columns of these submissions, for whoever can_see_submission_authors admits.
-- Anyone else gets no row for that submission, and the client reads its absence as "hidden".
create or replace function public.submission_authors (_submissions uuid[]) returns table (
	id uuid,
	authors uuid[],
	payments integer[],
	transactions uuid[]
) language sql security definer stable
set
	"search_path" to '' as $$
	select s.id, s.authors, s.payments, s.transactions
	from public.submissions s
	where s.id = any (_submissions)
		and public.can_see_submission_authors (s.id);
$$;

alter function public.submission_authors (uuid[]) OWNER to "postgres";

revoke
execute on function public.submission_authors (uuid[])
from
	public,
	anon;

grant
execute on function public.submission_authors (uuid[]) to authenticated;

-- The caller's own submissions, whole. Clients cannot filter by `authors` any more, since a
-- filter is a read, so this is how a scholar finds what they wrote.
create or replace function public.my_submissions () returns setof public.submissions language sql security definer stable
set
	"search_path" to '' as $$
	select s.*
	from public.submissions s
	where (select auth.uid ()) = any (s.authors);
$$;

alter function public.my_submissions () OWNER to "postgres";

revoke
execute on function public.my_submissions ()
from
	public,
	anon;

grant
execute on function public.my_submissions () to authenticated;

-- Who wrote a submission is private to the people can_see_submission_authors admits (#254),
-- and row-level security cannot hide a column. So, as with UPDATE above, the table-level
-- SELECT goes and every column but `authors`, `payments` and `transactions` is granted
-- back. Those three are read through submission_authors and my_submissions. A filter on a
-- revoked column is refused too (42501), which is what stops a client asking "which
-- submissions did this scholar write?". Policies may still read them: privilege checks
-- apply to the query's columns, not to a policy's.
revoke
select
	on public.submissions
from
	anon,
	authenticated;

grant
select
	(
		id,
		venue,
		externalid,
		previousid,
		previous,
		submission_type,
		title,
		expertise,
		status,
		completed_at,
		offers_closed,
		imported,
		note,
		created_at
	) on public.submissions to anon,
	authenticated;

-- A note's author is the author of the submission it thanks, and its recipients include
-- reviewers in roles that hide who that is (#254). So, as with submissions.authors, the
-- column is not selectable by clients: the table-level SELECT goes and every other column is
-- granted back. An author finds their own note through my_thanks. Policies may still read it.
revoke
select
	on public.thanks
from
	anon,
	authenticated;

grant
select
	(
		id,
		submission,
		venue,
		message,
		status,
		approver,
		decline_reason,
		created_at
	) on public.thanks to anon,
	authenticated;

-- Which of a submission's notes the caller wrote: the one thing a client used `author` for,
-- answered without revealing whose the others are (#254).
create or replace function public.my_thanks (_submission uuid) returns table (id uuid) language sql security definer stable
set
	"search_path" to '' as $$
	select t.id
	from public.thanks t
	where t.submission = _submission and t.author = (select auth.uid ());
$$;

alter function public.my_thanks (uuid) OWNER to "postgres";

revoke
execute on function public.my_thanks (uuid)
from
	public,
	anon;

grant
execute on function public.my_thanks (uuid) to authenticated;
