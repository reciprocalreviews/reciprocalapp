-- Let anyone the submission page shows the authors to see whether each one paid (an
-- Associate Editor saw "unknown transaction" for a paid charge).

-- The status of each charge on these submissions, for whoever may see who their authors are.
--
-- The transactions policy shows a charge to the people it moves tokens between, the
-- currency's minters and the venue's admins. An Associate Editor is none of those, so the
-- submission page told them an author's paid charge was "unknown", and the submissions list
-- showed a lock. Widening the policy would hand them the whole row, so this answers just
-- the question those pages ask.
--
-- It answers, per submission, the people the submission page shows its authors to: an
-- author, a venue admin, the submission's priority-0 editor, and an approved assignee none
-- of whose roles on it hide the authors. Anyone else gets no rows for that submission, so a
-- reviewer in an anonymous-author role learns nothing about who paid. SECURITY DEFINER, so
-- it sees past the transactions policy.
create or replace function public.submission_charges (_submissions uuid[]) returns table (id uuid, status public.transaction_status) language sql security definer stable
set
	"search_path" to '' as $$
	select t.id, t.status
	from public.submissions s
	join public.transactions t on t.id = any (s.transactions)
	where s.id = any (_submissions)
		and (
			(select auth.uid ()) = any (s.authors)
			or exists (
				select 1 from public.venues v
				where v.id = s.venue and (select auth.uid ()) = any (v.admins)
			)
			or exists (
				select 1
				from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = s.id and a.scholar = (select auth.uid ()) and r.priority = 0
			)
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
		);
$$;

alter function public.submission_charges (uuid[]) OWNER to "postgres";

revoke
execute on function public.submission_charges (uuid[])
from
	public,
	anon;

grant
execute on function public.submission_charges (uuid[]) to authenticated;
