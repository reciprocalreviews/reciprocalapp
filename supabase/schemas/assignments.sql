--------------------------------------
-- Schema
-- Individuals who could be assigned to review a particular paper
create table if not exists public.assignments (
	-- The unique ID of the offer
	id uuid default gen_random_uuid() not null,
	-- The venue to which this assignment corresponds
	venue uuid not null,
	-- The submission the offer is for
	submission uuid not null,
	-- The scholar who made the offer
	scholar uuid not null,
	-- The role the offer is for
	role uuid not null,
	-- True if an offer by the reviewer.
	offer boolean default false not null,
	-- True if the assignment has been approved
	approved boolean default false not null,
	-- True if the assignment has been completed
	completed boolean default false not null,
	-- The volunteer's chosen preference level for this submission. Only meaningful
	-- when offer=true and the venue has defined preference levels; null otherwise.
	preferenceid uuid,
	-- Timestamp when the assignment was created
	created_at timestamp with time zone default timezone ('utc'::text, now()) not null,
	-- When it was approved, which decides the versions of a paper's files its holder may open
	-- (submission_files.sql). Kept by the stamp_assignment_approval trigger. Null while it is not
	-- approved, and for one approved before this was recorded.
	approved_at timestamp with time zone default null,
	-- When they said they have no conflict and will keep the paper confidential, which someone
	-- assigned to a paper reviewed here does before they can open its files. Accepting an
	-- invitation says it; someone whose offer was approved says it on the paper's page
	-- (review_invitations.sql).
	confirmed_at timestamp with time zone default null,
	-- When the review is due, on a paper reviewed here.
	due_at timestamp with time zone default null,
	-- When the scholar requested compensation for this assignment (null until
	-- they do). Distinguishes finished work awaiting an approver from a review
	-- still in progress, so the daily remind function can nag approvers about
	-- the former without nagging them about the latter. Written by
	-- public.request_compensation, which also creates the row when the scholar has
	-- none: an unapproved, non-offer row carrying this stamp is a CLAIM, work done for
	-- a submission nobody on the platform seated them on (typically an imported one
	-- whose editor has not joined yet), waiting for an approver to approve and pay it
	-- in one step (complete_assignment) or decline it (decline_offer).
	compensation_requested_at timestamp with time zone default null,
	-- When an approver declined this offer or claim (null unless declined). An offer has three states:
	-- pending (offer, not approved, not declined), approved, and declined. Declining is a
	-- courtesy an approver may extend -- an offer sets no expectation of a reply, so leaving it
	-- alone is always allowed -- but a decline is an explicit signal to a person, so it is
	-- never silent: decline_reason is required and is sent to the volunteer. Written only by
	-- public.decline_offer, and cleared when an approver approves the offer after all.
	declined_at timestamp with time zone default null,
	-- Who declined it. Nulled if that scholar is erased; the decline itself stands.
	declined_by uuid default null,
	-- The approver's explanation, sent to the volunteer. Required whenever declined_at is set.
	-- When the approver chose one of the venue's decline_reasons, this is a copy of its text
	-- as it read then, so editing or deleting the reason later never rewrites what the
	-- volunteer was told.
	decline_reason text default null,
	-- Which of the venue's decline_reasons was chosen, if any; null when the approver wrote
	-- their own, or when the reason has since been deleted. What makes declines countable.
	decline_reason_id uuid default null,
	constraint assignments_decline_reason_id_check check (
		decline_reason_id is null
		or declined_at is not null
	),
	constraint assignments_decline_shape_check check ((declined_at is null)=(decline_reason is null)),
	constraint assignments_decline_reason_check check (
		decline_reason is null
		or char_length(btrim(decline_reason)) between 1 and 1000
	),
	constraint assignments_decline_only_offers_check check (
		declined_at is null
		or (
			(
				offer
				or compensation_requested_at is not null
			)
			and not approved
			and not completed
		)
	)
);

alter table public.assignments OWNER to "postgres";

alter table only public.assignments
add constraint "assignments_pkey" primary key (id);

alter table only public.assignments
add constraint "assignments_role_fkey" foreign KEY (role) references public.roles (id) on delete cascade;

alter table only public.assignments
add constraint "assignments_scholar_fkey" foreign KEY (scholar) references public.scholars (id) on delete cascade;

alter table only public.assignments
add constraint "assignments_submission_fkey" foreign KEY (submission) references public.submissions (id) on delete cascade;

alter table only public.assignments
add constraint "assignments_venue_fkey" foreign KEY (venue) references public.venues (id) on delete cascade;

alter table only public.assignments
add constraint "assignments_declined_by_fkey" foreign KEY (declined_by) references public.scholars (id) on delete set null;

alter table only public.assignments
add constraint "assignments_decline_reason_id_fkey" foreign KEY (decline_reason_id) references public.decline_reasons (id) on delete set null;

alter table only public.assignments
add constraint "assignments_preferenceid_fkey" foreign KEY (preferenceid) references public.preference_levels (id) on delete set null;

--------------------------------------
-- Indexes
create index "assignments_scholar_index" on public.assignments using "btree" (scholar);

create index "assignments_submission_index" on public.assignments using "btree" (submission);

create index "idx_assignments_completed" on public.assignments using "btree" (completed);

--------------------------------------
-- Functions
-- Recusal: whether a scholar has a stake in a submission that keeps them out of handling
-- it. They wrote it, or they declared a conflict of interest on it. One definition, so the
-- two are never treated differently: a declared conflict used to be checked in some places
-- and authorship in none, and a venue admin is as likely to submit to their own venue as
-- to have a conflict with someone who did.
--
-- plpgsql rather than sql so the body is not resolved at creation: public.conflicts is
-- declared after this file. Not callable through the API: it answers about any scholar,
-- and "does this person have a conflict on that submission" is itself private. Other
-- SECURITY DEFINER functions call it as their owner.
create or replace function public._is_recused (_submission uuid, _scholar uuid) returns boolean language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return _scholar is not null and (
		exists (
			select 1 from public.submissions s
			where s.id = _submission and _scholar = any (s.authors)
		)
		or exists (
			select 1 from public.conflicts c
			where c.submissionid = _submission and c.scholarid = _scholar
		)
	);
end;
$$;

alter function public._is_recused (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._is_recused (uuid, uuid)
from
	public,
	anon,
	authenticated;

-- The same question about the caller, which is all a policy or a client may ask.
create or replace function public.is_recused (_submission uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select public._is_recused(_submission, (select auth.uid()));
$$;

alter function public.is_recused (uuid) OWNER to "postgres";

revoke
execute on function public.is_recused (uuid)
from
	public,
	anon;

grant
execute on function public.is_recused (uuid) to authenticated;

-- The single definition of "may this scholar approve an assignment for this role
-- on this submission" — a venue admin, the submission's priority-0 editor, or the
-- holder of the approving role, each requiring an APPROVED ASSIGNMENT on this
-- submission. Never someone recused on the submission, whichever of the three they are:
-- every policy and function that asks this question inherits that.
-- Mirrored in TypeScript by src/lib/data/canApproveAssignment.ts.
create or replace function public.can_approve_assignment (_submission uuid, _role uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select not public.is_recused(_submission) and (exists (
		-- A venue admin can approve anything in their venue.
		select 1
		from public.submissions s
		where s.id = _submission and public.isAdmin(s.venue)
	) or exists (
		-- The priority-0 editor OF THIS SUBMISSION can approve any role on it.
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission
		  and a.scholar = (select auth.uid())
		  and a.approved
		  and r.priority = 0
	) or exists (
		-- Whoever holds the role that approves the role in question, on this submission.
		select 1
		from public.assignments a
		join public.roles target on target.id = _role
		where a.submission = _submission
		  and a.scholar = (select auth.uid())
		  and a.approved
		  and target.approver is not null
		  and a.role = target.approver
	));
$$;

alter function public.can_approve_assignment (uuid, uuid) OWNER to "postgres";

revoke
execute on function public.can_approve_assignment (uuid, uuid)
from
	public;

grant
execute on function public.can_approve_assignment (uuid, uuid) to authenticated;

-- Who is told that an offer arrived: the people who will answer it, not everyone who
-- edits the venue. Mailing every admin and priority-0 volunteer about every offer buried
-- the people who could act on it in mail about submissions they had nothing to do with.
--
-- Only whoever holds the offered-for role's approving role on this submission -- the
-- approver branch of can_approve_assignment above -- minus the volunteer and anyone
-- conflicted on the submission. There is deliberately no fallback. It used to fall to the
-- submission's priority-0 editor and then the venue's admins, which mailed an
-- editor-in-chief seated on every submission about every volunteer for a submission that had no
-- associate editor yet. With nobody to tell, nobody is told: the offer waits in the
-- submission's pending count for whoever seats an approver, and a role with no approver
-- configured sends no offer mail at all.
--
-- SECURITY DEFINER because the volunteer cannot see the approvers' assignments, and gated
-- on the caller having offered for this role on this submission, so it cannot be used to
-- learn who reviews or edits a submission one has no part in. plpgsql rather than sql so
-- the body is not resolved at creation: public.conflicts is declared after this file.
create or replace function public.offer_notice_recipients (_submission uuid, _role uuid) returns setof uuid language plpgsql security definer STABLE
set
	search_path to '' as $$
begin
	return query
	select distinct a.scholar
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission
	  and a.approved
	  and a.role = target.approver
	  and a.scholar <> (select auth.uid())
	  and not public._is_recused(_submission, a.scholar)
	  and exists (
		select 1
		from public.assignments b
		where b.submission = _submission
		  and b.role = _role
		  and b.offer
		  and b.scholar = (select auth.uid())
	  );
end;
$$;

alter function public.offer_notice_recipients (uuid, uuid) OWNER to "postgres";

-- Explicitly revoked, not merely un-granted: Supabase's ALTER DEFAULT PRIVILEGES hands anon
-- EXECUTE on every function created in `public` at creation time.
revoke
execute on function public.offer_notice_recipients (uuid, uuid)
from
	public,
	anon;

grant
execute on function public.offer_notice_recipients (uuid, uuid) to authenticated;

-- The second rule in this family, and deliberately not the same question as the one
-- above: "may I take this submission?", not "may I approve it for someone else?".
--
-- It exists because the venue's own editors could not seat themselves. The priority-0
-- role has no approver, so the approver branch of can_approve_assignment is never true
-- for it, and its editor branch requires an approved priority-0 assignment on the very
-- submission being claimed — which is self-perpetuating. That left isAdmin() as
-- the only way anyone became the first editor on a submission, so an Editor-role
-- volunteer who was not also a venue admin could be told a submission needed them and be
-- unable to do anything about it.
--
-- Narrow on every axis: the caller only, the venue's priority-0 role only, and only while
-- the submission has no priority-0 assignment at all. It cannot seat anyone else, seat
-- anyone in another role, or displace an editor who is already there.
--
-- SECURITY DEFINER is load-bearing rather than habitual: the emptiness test reads
-- public.assignments, which is itself RLS-gated, so the same test written inline in the
-- policy would see only the rows the claimer may select and would report "no editor" for
-- a submission that already has one. Mirrored in TypeScript by
-- src/lib/data/canClaimEditor.ts.
create or replace function public.can_claim_editor_role (_submission uuid, _role uuid) returns boolean language sql security definer STABLE
set
	search_path to '' as $$
	select exists (
		select 1
		from public.submissions s
		join public.roles r
			on r.id = _role and r.venueid = s.venue and r.priority = 0
		join public.volunteers v
			on v.roleid = r.id
			and v.scholarid = (select auth.uid())
			and v.active
			and v.accepted = 'accepted'
		where s.id = _submission
		  -- Never a submission the caller wrote or has a conflict on.
		  and not public.is_recused(_submission)
		  and not exists (
				select 1
				from public.assignments a
				join public.roles ar on ar.id = a.role
				where a.submission = _submission and ar.priority = 0
			)
	);
$$;

alter function public.can_claim_editor_role (uuid, uuid) OWNER to "postgres";

revoke
execute on function public.can_claim_editor_role (uuid, uuid)
from
	public;

grant
execute on function public.can_claim_editor_role (uuid, uuid) to authenticated;

-- Whether a submission has anyone in a priority-0 role, and nothing else about who.
--
-- The venue's editors can see their venue's submissions but none of its assignments, so
-- the submissions list had no way to tell whether a submission already had an editor —
-- it inferred from the assignment rows it could see, and for a non-admin editor that is
-- none of them, so every submission looked unclaimed. Widening the assignments policy
-- would have handed reviewer identities to more people to answer a yes/no question, so
-- this answers the question instead.
--
-- SECURITY DEFINER, so it sees past the assignments policy; the pair below is what keeps
-- that narrow. It discloses one bit, and only about a submission whose id the caller
-- already holds.
create or replace function public.submission_has_editor (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and r.priority = 0
	);
$$;

alter function public.submission_has_editor (uuid) OWNER to "postgres";

revoke
execute on function public.submission_has_editor (uuid)
from
	public;

grant
execute on function public.submission_has_editor (uuid) to authenticated;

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

-- Whether a paper reviewed here is waiting for its authors to pay: any author's charge is not
-- approved, and the venue has review wait for that. Never true of a paper reviewed elsewhere.
create or replace function public._awaiting_payment (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select 1
		from public.submissions s
		join public.venues v on v.id = s.venue
		join public.transactions t on t.id = any (s.transactions)
		where s.id = _submission
			and s.hosted
			and s.status = 'reviewing'
			and v.review_waits_for_payment
			and t.status <> 'approved'
	);
$$;

alter function public._awaiting_payment (uuid) OWNER to "postgres";

revoke
execute on function public._awaiting_payment (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- The same, for whoever may know what the authors were charged. Anyone else is told false.
create or replace function public.awaits_payment (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select public.can_see_submission_authors(_submission) and public._awaiting_payment(_submission);
$$;

alter function public.awaits_payment (uuid) OWNER to "postgres";

revoke
execute on function public.awaits_payment (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.awaits_payment (uuid) to authenticated;

-- Whether a paper reviewed here is still in review and no editor has passed its check
-- (editor_checks.sql).
create or replace function public._awaiting_check (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.stage not in ('checked', 'decided') and s.status = 'reviewing'
	);
$$;

alter function public._awaiting_check (uuid) OWNER to "postgres";

revoke
execute on function public._awaiting_check (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- While a paper waits, nobody but its editor is assigned and it is not opened to volunteers. The
-- same goes for one its authors withdrew or an editor rejected or decided about, until its editor closes it out, and for one reviewed
-- here until an editor has checked it (editor_checks.sql).
-- Triggers rather than a check in each function, because a dozen of them seat people.
create or replace function public.review_waits_for_payment () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
begin
	if tg_table_name = 'submissions' then
		if new.stage = 'withdrawn' then
			raise exception 'The authors withdrew this submission' using errcode = 'RR056';
		end if;
		if new.stage = 'rejected' then
			raise exception 'An editor rejected this submission' using errcode = 'RR074';
		end if;
		if new.stage = 'decided' then
			raise exception 'A decision about this submission was released' using errcode = 'RR104';
		end if;
		if public._awaiting_payment(new.id) then
			raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
		end if;
		if public._awaiting_check(new.id) then
			raise exception 'An editor has not checked this submission' using errcode = 'RR072';
		end if;
	elsif (select r.priority from public.roles r where r.id = new.role) = 0 then
		return new;
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'withdrawn' and s.status = 'reviewing'
	) then
		raise exception 'The authors withdrew this submission' using errcode = 'RR056';
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'rejected' and s.status = 'reviewing'
	) then
		raise exception 'An editor rejected this submission' using errcode = 'RR074';
	elsif exists (
		select from public.submissions s
		where s.id = new.submission and s.stage = 'decided' and s.status = 'reviewing'
	) then
		raise exception 'A decision about this submission was released' using errcode = 'RR104';
	elsif public._awaiting_payment(new.submission) then
		raise exception 'This submission is waiting for its authors to pay' using errcode = 'RR052';
	elsif public._awaiting_check(new.submission) then
		raise exception 'An editor has not checked this submission' using errcode = 'RR072';
	end if;
	return new;
end;
$$;

alter function public.review_waits_for_payment () OWNER to "postgres";

revoke
execute on function public.review_waits_for_payment ()
from
	public,
	anon,
	authenticated,
	service_role;

create or replace trigger submissions_wait_for_payment
before update of offers_closed on public.submissions for each row when (
	old.offers_closed
	and not new.offers_closed
)
execute function public.review_waits_for_payment ();

create or replace trigger assignments_wait_for_payment_on_insert
before insert on public.assignments for each row when (new.approved)
execute function public.review_waits_for_payment ();

create or replace trigger assignments_wait_for_payment_on_approval
before update of approved on public.assignments for each row when (
	new.approved
	and not old.approved
)
execute function public.review_waits_for_payment ();

-- Whether people are asked to review this paper rather than assigned to it: it is reviewed here, and
-- still in review.
create or replace function public._invites_reviewers (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select exists (
		select from public.submissions s
		where s.id = _submission and s.hosted and s.status = 'reviewing'
	);
$$;

alter function public._invites_reviewers (uuid) OWNER to "postgres";

revoke
execute on function public._invites_reviewers (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Nobody is put on such a paper below its top role without agreeing to it: they accept an
-- invitation (review_invitations.sql), or offer and are approved. An offer or claim is made only by
-- the person it is about, or approving one someone else wrote would get around this. A trigger
-- rather than a check in each function, for the same reason as above. It doesn't bind the
-- database's own jobs, which act for nobody.
create or replace function public.reviewers_agree () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if _caller is null
		or not public._invites_reviewers(new.submission)
		or (select r.priority from public.roles r where r.id = new.role) = 0
		or (tg_op = 'INSERT' and not new.approved and new.scholar = _caller)
		or (tg_op = 'UPDATE' and old.offer)
		or (new.approved and new.scholar = _caller and exists (
			select from public.review_invitations i
			where i.submission = new.submission and i.role = new.role and i.scholar = _caller
				and i.status = 'accepted'
		))
		-- Someone who reviewed it agreed to, though they gave up their seat when it was withheld.
		or (tg_op = 'UPDATE' and exists (
			select from public.reviews r
			join public.review_versions v on v.review = r.id
			where r.assignment = new.id and r.scholar = new.scholar
		)) then
		return new;
	end if;
	raise exception 'People are invited to review this submission, not assigned' using errcode = 'RR075';
end;
$$;

alter function public.reviewers_agree () OWNER to "postgres";

revoke
execute on function public.reviewers_agree ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger reviewers_agree_on_insert
before insert on public.assignments for each row
execute function public.reviewers_agree ();

create trigger reviewers_agree_on_approval
before update of approved on public.assignments for each row when (
	new.approved
	and not old.approved
)
execute function public.reviewers_agree ();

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

-- Whether the submission's editor has closed volunteering for it.
--
-- The assignments INSERT policy needs this, and cannot read public.submissions itself:
-- the submissions SELECT policy reads public.assignments, so the policy would recurse.
-- SECURITY DEFINER, so it sees past both. It discloses one bit, about a submission whose
-- id the caller already holds.
create or replace function public.submission_offers_closed (_submission uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	select coalesce(
		(select s.offers_closed from public.submissions s where s.id = _submission),
		false
	);
$$;

alter function public.submission_offers_closed (uuid) OWNER to "postgres";

-- The INSERT policy is granted to authenticated only, so anon needs no EXECUTE.
revoke
execute on function public.submission_offers_closed (uuid)
from
	public,
	anon;

grant
execute on function public.submission_offers_closed (uuid) to authenticated;

-- Open or close it to volunteers on a submission that is still under review.
--
-- Whoever may answer volunteers for the submission may do this: whoever passes
-- can_approve_assignment for some role that takes offers at its venue -- a venue admin, the
-- submission's priority-0 editor, or the holder of an offer-approving role seated on it,
-- such as its Associate Editor. The flag is the submission's, so closing it closes
-- volunteering in every role.
--
-- An RPC rather than a column grant because the submissions UPDATE policy admits
-- authors and editors only, and widening it to approvers would hand them the title,
-- type and expertise as well. offers_closed is therefore left out of the column grant,
-- like status, and this is the only client path that writes it.
create or replace function public.set_submission_open_to_volunteers (_submission uuid, _open boolean) returns void language plpgsql security definer
set
	"search_path" to '' as $$
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required' using errcode = '42501';
	end if;

	if not exists (
		select 1
		from public.submissions s
		join public.roles r on r.venueid = s.venue
		where s.id = _submission
			and r.takes_offers
			and public.can_approve_assignment(_submission, r.id)
	) then
		raise exception 'Only someone who may answer volunteers for this submission may open or close its volunteering'
			using errcode = '42501';
	end if;

	update public.submissions set offers_closed = not _open where id = _submission;
end;
$$;

alter function public.set_submission_open_to_volunteers (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.set_submission_open_to_volunteers (uuid, boolean)
from
	public,
	anon;

grant
execute on function public.set_submission_open_to_volunteers (uuid, boolean) to authenticated;

-- The list form, and the one the application actually calls. SECURITY INVOKER, so the
-- scan of public.submissions runs under the caller's own policy: a caller gets exactly
-- one row per submission they may already see, each carrying that one bit.
create or replace function public.venue_submission_editors (_venue uuid) returns table (submission uuid, has_editor boolean) language sql security invoker stable
set
	"search_path" to '' as $$
	select s.id, public.submission_has_editor(s.id)
	from public.submissions s
	where s.venue = _venue;
$$;

alter function public.venue_submission_editors (uuid) OWNER to "postgres";

revoke
execute on function public.venue_submission_editors (uuid)
from
	public;

grant
execute on function public.venue_submission_editors (uuid) to authenticated;

-- What the signed-in scholar still has to do, as their profile's Tasks table renders it.
--
-- Two rules in one function, because they are one question: which of my assignments is
-- actually waiting on me?
--
-- 1. Work I have finished is not waiting on me. An assignment with compensation_requested_at
--    set is awaiting an APPROVER, and belongs on their list -- getAssignmentsAwaitingCompensation
--    already puts it there -- rather than on mine. supabase/functions/remind/index.ts draws the
--    same line for the same reason.
--
-- 2. A priority-0 (editor) assignment is seated on EVERY submission at a venue with a sole
--    editor: create_submission and bulk_import_submissions both do it, and the row stays
--    approved-and-uncompleted for the life of the paper, because only mark_submission_done
--    completes it. It is a standing seat, not a piece of work. Listing them all told an editor
--    their entire venue was a personal to-do list, labelled every paper in it a "review" they
--    were not doing, and buried the submissions that genuinely did need them. So an editor row
--    appears only when the submission is actually waiting on the editor:
--      'unstaffed' -- nobody is seated in a non-editor role yet, so review cannot start until
--                     the editor recruits or approves someone.
--      'ready'     -- every seated non-editor assignment is settled. That is exactly the
--                     blocker set mark_submission_done computes, so this list and that button
--                     can never disagree about whether a paper can be closed.
--    Anything between the two -- reviewers seated and working -- is waiting on the reviewers,
--    not on the editor, and drops off.
--    A paper reviewed here is never 'unstaffed': public.papers_needing_attention says what one
--    needs. One that was withdrawn or rejected is 'ready', since all that is left is closing it.
--
-- SECURITY DEFINER is load-bearing here rather than habitual, and for the same reason as
-- submission_has_editor above: whether a submission is waiting on its editor is an aggregate
-- over SIBLING assignment rows, and the assignments SELECT policy admits those to an editor
-- only `and not public.isConflicted(submission)`. Run as the caller, a conflicted editor would
-- see no siblings and every one of their submissions would report 'unstaffed' -- the dangerous
-- direction, since it is the one that puts rows back on the list. It reports only on the
-- caller's OWN assignments, so it discloses nothing they could not already select.
create or replace function public.scholar_tasks () returns table (
	assignment uuid,
	submission uuid,
	title text,
	venue uuid,
	role uuid,
	role_name text,
	priority integer,
	state text
) language sql security definer stable
set
	"search_path" to '' as $$
	with mine as (
		select a.id as assignment, a.submission, r.id as role, r.name as role_name, r.priority
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.scholar = (select auth.uid())
			and a.approved
			and not a.completed
			and a.compensation_requested_at is null
	)
	select
		m.assignment,
		s.id,
		s.title,
		s.venue,
		m.role,
		m.role_name,
		m.priority,
		case
			when m.priority > 0 then 'assigned'
			when s.stage in ('withdrawn', 'rejected', 'decided') then 'ready'
			when not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			) then 'unstaffed'
			else 'ready'
		end
	from mine m
	join public.submissions s on s.id = m.submission
	where m.priority > 0
		or (
			s.status = 'reviewing'
			and not exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission
					and o.approved
					and not o.completed
					and orr.priority > 0
			)
			and (not s.hosted or s.stage in ('withdrawn', 'rejected', 'decided') or exists (
				select 1
				from public.assignments o
				join public.roles orr on orr.id = o.role
				where o.submission = m.submission and o.approved and orr.priority > 0
			))
		)
	order by s.created_at desc, m.assignment;
$$;

alter function public.scholar_tasks () OWNER to "postgres";

revoke
execute on function public.scholar_tasks ()
from
	public,
	anon;

grant
execute on function public.scholar_tasks () to authenticated;

-- The roles this scholar approves on, derived from the roles they themselves hold.
--
-- Deliberately its own query rather than a map over scholar_tasks. The profile load used to
-- fetch every assignment, render them as tasks, and map that same array to role ids -- so
-- narrowing what is DISPLAYED silently deleted the approver's "pending assignment" and
-- "compensation to approve" rows. They are different questions; they now have separate
-- answers, and the filter below is deliberately the OLD one -- no priority test and no
-- compensation_requested_at test -- so that narrowing the task list cannot reach it.
--
-- SECURITY INVOKER: roles is world-readable and the subquery reads only
-- scholar = auth.uid(), which the assignments SELECT policy's first branch always admits.
create or replace function public.scholar_approver_roles () returns table (role uuid) language sql security invoker stable
set
	"search_path" to '' as $$
	select distinct r.id
	from public.roles r
	where r.approver in (
		select a.role
		from public.assignments a
		where a.scholar = (select auth.uid()) and a.approved and not a.completed
	);
$$;

alter function public.scholar_approver_roles () OWNER to "postgres";

revoke
execute on function public.scholar_approver_roles ()
from
	public,
	anon;

grant
execute on function public.scholar_approver_roles () to authenticated;

-- How much each of the given scholars is already reviewing, for the editors choosing them.
--
-- Whether the caller helps run the venue's reviewing, and so may see the counts the
-- volunteers roster scouts with (assignment_loads, completed_counts): an admin, or a
-- scholar who volunteers for (accepted) or holds an active seat in the priority-0 role or
-- a role that approves another. The volunteer half mirrors src/lib/data/isVenueApprover.ts,
-- so an editor scouting the roster before any paper is theirs sees the same numbers; the
-- seat half covers someone approving without a volunteer record. Anyone else: false.
create or replace function public.can_scout_volunteers (_venue uuid) returns boolean language sql security definer stable
set
	"search_path" to '' as $$
	with approving as (
		select held.id
		from public.roles held
		where held.venueid = _venue
		  and (held.priority = 0 or exists (select 1 from public.roles r where r.approver = held.id))
	)
	select public.isAdmin(_venue) or exists (
		select 1
		from public.volunteers v
		where v.scholarid = (select auth.uid())
		  and v.accepted = 'accepted'
		  and v.roleid in (select id from approving)
	) or exists (
		select 1
		from public.assignments a
		where a.scholar = (select auth.uid())
		  and a.approved
		  and not a.completed
		  and a.role in (select id from approving)
	);
$$;

alter function public.can_scout_volunteers (uuid) OWNER to "postgres";

revoke
execute on function public.can_scout_volunteers (uuid)
from
	public,
	anon;

grant
execute on function public.can_scout_volunteers (uuid) to authenticated;

-- A reviewer's papers cap (volunteers.papers) means something only next to how many papers
-- they already have. Counting that from the client undercounted: the assignments SELECT
-- policy shows an associate editor only the submissions they handle, so a reviewer with
-- four papers across the venue could read as one of one to the editor about to invite a
-- fifth. That is how a reviewer came to be invited far past the cap they set.
--
-- SECURITY DEFINER so the count is the true one, and it returns ONLY counts: never which
-- submissions, so it reveals no more than "this person is busy". Rows:
--   (scholar, role, count, invited) -- approved, uncompleted assignments in _venue in that
--                             role, and unanswered invitations to it, which are not work yet.
--   (scholar, null, count, 0) -- the same assignments across every OTHER venue, editor seats excluded:
--                             a sole editor is seated on every submission of their venue
--                             for its whole life (see scholar_tasks), which is a standing
--                             seat rather than papers to review.
-- Rows with neither are omitted. Ordered so the client can page past PostgREST's max_rows.
--
-- Papers the caller wrote or has a conflict with are left out, or an editor could learn who
-- reviews their own paper by watching whose count changes.
--
-- plpgsql rather than sql because public.review_invitations is declared after this file.
--
-- Only someone who helps run the venue's reviewing gets rows: see can_scout_volunteers.
create or replace function public.assignment_loads (_venue uuid, _scholars uuid[]) returns table (
	scholar uuid,
	role uuid,
	count integer,
	invited integer
) language plpgsql security definer stable
set
	"search_path" to '' as $$
#variable_conflict use_column
declare
	_caller uuid := (select auth.uid());
begin
	if not public.can_scout_volunteers(_venue) then
		return;
	end if;
	return query
	select l.scholar, l.role, sum(l.active)::integer, sum(l.asked)::integer
	from (
		select a.scholar, case when a.venue = _venue then a.role end as role, 1 as active, 0 as asked
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.scholar = any (_scholars)
		  and a.approved
		  and not a.completed
		  and (a.venue = _venue or r.priority > 0)
		  and not public._is_recused(a.submission, _caller)
		union all
		select i.scholar, i.role, 0, 1
		from public.review_invitations i
		join public.submissions s on s.id = i.submission
		where i.scholar = any (_scholars)
		  and i.status = 'invited'
		  and s.venue = _venue
		  and not public._is_recused(i.submission, _caller)
	) l
	group by l.scholar, l.role
	order by 1, 2 nulls last;
end;
$$;

alter function public.assignment_loads (uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.assignment_loads (uuid, uuid[])
from
	public,
	anon;

grant
execute on function public.assignment_loads (uuid, uuid[]) to authenticated;

-- How many reviews each scholar has finished at the venue, for the volunteers roster's
-- track record: someone who has completed work here is the strongest evidence of fit a
-- venue has. Counts only, never which submissions, and only for the same people
-- assignment_loads answers, since the ordering it drives is shown to no one else.
-- Rows: (scholar, count) for approved, completed assignments in _venue in any role, leaving out
-- papers the caller wrote or has a conflict with, as assignment_loads does. Zero
-- counts are omitted. Ordered so the client can page past PostgREST's max_rows.
create or replace function public.completed_counts (_venue uuid, _scholars uuid[]) returns table (scholar uuid, count integer) language sql security definer stable
set
	"search_path" to '' as $$
	select a.scholar, count(*)::integer
	from public.assignments a
	where public.can_scout_volunteers(_venue)
	  and a.venue = _venue
	  and a.scholar = any (_scholars)
	  and a.approved
	  and a.completed
	  and not public._is_recused(a.submission, (select auth.uid()))
	group by a.scholar
	order by 1;
$$;

alter function public.completed_counts (uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.completed_counts (uuid, uuid[])
from
	public,
	anon;

grant
execute on function public.completed_counts (uuid, uuid[]) to authenticated;

create or replace function public.isAssigned (_submissionid uuid) RETURNS boolean LANGUAGE sql SECURITY DEFINER STABLE
set
	"search_path" to '' as $$
	select (exists (select id from public.assignments where submission=_submissionid and scholar=(select auth.uid()) and approved=true))
$$;

alter function public.isAssigned (_submissionid uuid) OWNER to "postgres";

grant all on FUNCTION public.isAssigned (_submissionid uuid) to "anon";

grant all on FUNCTION public.isAssigned (_submissionid uuid) to "authenticated";

grant all on FUNCTION public.isAssigned (_submissionid uuid) to "service_role";

-- True if the current scholar has a declared conflict of interest on the given
-- submission. plpgsql (not sql) so the body's reference to public.conflicts is
-- resolved at run time, since the conflicts table loads after this file.
create or replace function public.isConflicted (_submissionid uuid) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER STABLE
set
	"search_path" to '' as $$
begin
	return exists (
		select 1
		from public.conflicts
		where submissionid = _submissionid and scholarid = (select auth.uid())
	);
end;
$$;

alter function public.isConflicted (_submissionid uuid) OWNER to "postgres";

grant all on FUNCTION public.isConflicted (_submissionid uuid) to "anon";

grant all on FUNCTION public.isConflicted (_submissionid uuid) to "authenticated";

grant all on FUNCTION public.isConflicted (_submissionid uuid) to "service_role";

-- True if the current scholar is an author of the given submission. SECURITY
-- DEFINER so the assignments SELECT policy can read submissions.authors without
-- triggering the submissions RLS policy (which itself reads assignments — that
-- mutual reference would otherwise be infinite recursion).
create or replace function public.isAuthor (_submissionid uuid) returns boolean language sql security definer STABLE
set
	"search_path" to '' as $$
	select exists (
		select 1 from public.submissions
		where id = _submissionid and (select auth.uid()) = any (authors)
	);
$$;

alter function public.isAuthor (_submissionid uuid) OWNER to "postgres";

grant all on FUNCTION public.isAuthor (_submissionid uuid) to "anon";

grant all on FUNCTION public.isAuthor (_submissionid uuid) to "authenticated";

grant all on FUNCTION public.isAuthor (_submissionid uuid) to "service_role";

--------------------------------------
-- Security
alter table public.assignments enable row level security;

-- We declare the select policy for submissions after the assigments table is created.
create policy "admins, authors, assigned, and volunteers can view submissions" on "public"."submissions" as permissive for
select
	to anon,
	authenticated using (
		public.isadmin (venue)
		or (
			(
				select
					auth.uid ()
			)=any (authors)
		)
		or (
			-- An accepted volunteer on a role that takes offers, deciding what to volunteer for...
			exists (
				select
					volunteers.id
				from
					public.volunteers
				where
					volunteers.scholarid=(
						select
							auth.uid ()
					)
					and volunteers.accepted='accepted'::invited
					and volunteers.roleid=any (
						array(
							select
								roles.id
							from
								public.roles
							where
								roles.venueid=submissions.venue
								and roles.takes_offers=true
						)
					)
			)
			-- ...but only while the submission is open to volunteers, unless the volunteer
			-- already has an assignment on it (a pending offer, say), which should not
			-- point at a submission they can no longer open.
			and (
				not submissions.offers_closed
				or exists (
					select
						assignments.id
					from
						public.assignments
					where
						assignments.submission=submissions.id
						and assignments.scholar=(
							select
								auth.uid ()
						)
				)
			)
		)
		or exists (
			select
				assignments.id
			from
				public.assignments
			where
				assignments.submission=submissions.id
				and assignments.approved=true
				and assignments.scholar=(
					select
						auth.uid ()
				)
		)
		-- The venue's editors, whether or not they are venue admins and whether or not
		-- they are assigned to this submission yet. Every other branch above requires a
		-- foothold ON the submission, so a priority-0 volunteer who was not also an admin
		-- could not see an unassigned submission at all -- which made a submission
		-- waiting for an editor invisible to precisely the people meant to pick it up.
		-- Deliberately the more generous of the two editor rules: isPriorityZero asks only
		-- that the role be accepted, while can_claim_editor_role also requires the
		-- volunteer to be active, because seeing a venue's work is not the same as taking
		-- a piece of it on.
		or public.isPriorityZero (submissions.venue)
	);

-- We declare the submissions update policy after the assignments table is created
-- So we can refer to the assignments.
create policy "authors and editors can update submissions" on public.submissions
for update
	to authenticated using (
		-- The authenticated scholar has a top priority role on this submission
		(
			exists (
				select
					id
				from
					public.assignments
				where
					assignments.submission=submissions.id
					and scholar=(
						select
							auth.uid ()
					)
					and approved=true
					and exists (
						select
							id
						from
							public.roles
						where
							id=assignments.role
							and priority=0
					)
			)
		)
		-- The authenticated scholar is an author on this submission
		or (
			(
				select
					auth.uid ()
			)=any (authors)
		)
	);

-- Assignment visibility: the assigned scholar always sees their own assignment.
-- Otherwise, only whoever may approve it on this submission may see it -- a venue
-- admin, the submission's editor, or the holder of the approving role on it -- and
-- never if that viewer is conflicted on the submission.
create policy "assignees and approvers can see assignments" on public.assignments for
select
	to authenticated using (
		(
			-- The assigned scholar can see their own assignment.
			(
				scholar=(
					select
						auth.uid () as "uid"
				)
			)
			-- Whoever may approve this assignment may see it, unless they are
			-- conflicted on the submission. can_approve_assignment covers venue
			-- admins itself.
			or (
				public.can_approve_assignment (submission, role)
				and not public.isConflicted (submission)
			)
			-- Open review: when the venue is not anonymous, the submission's
			-- authors may see who is assigned (unless they are conflicted). Only
			-- who is ASSIGNED: a pending or declined offer is a conversation between
			-- the volunteer and the approvers, and a declined one carries the
			-- approver's reasons for turning a reviewer down.
			or (
				approved
				and (
					select
						not anonymous_assignments
					from
						public.venues
					where
						id=venue
				)
				and public.isAuthor (submission)
				and not public.isConflicted (submission)
			)
		)
	);

create policy "assignees and approvers can update assignments" on public.assignments
for update
	to authenticated using (
		(
			(
				scholar=(
					select
						auth.uid () as "uid"
				)
			)
			or public.can_approve_assignment (submission, role)
		)
	);

-- A declined offer cannot be deleted by its volunteer. The decline stands as the record of
-- the approver's answer, and deleting it would also let the volunteer offer again as if it
-- had never been answered. An approver reverses a decline by approving the offer.
create policy "assignees can delete assignments" on "public"."assignments" for delete to authenticated using (
	(
		scholar=(
			select
				auth.uid () as "uid"
		)
		and declined_at is null
	)
);

create policy "admins, approvers and volunteers can create assignments" on "public"."assignments" for insert to "authenticated"
with
	check (
		(
			-- Whoever may approve an assignment for this role on this submission may
			-- create one. Covers venue admins and the submission's editor.
			--
			-- The old rule paired a venue-wide approver check with isAssigned, which
			-- asks only for an approved assignment in SOME role on the submission --
			-- so a scholar seated as a plain reviewer, who also volunteered in the
			-- approving role venue-wide, could seat further reviewers alongside
			-- themselves. The approver seated here may still seat anyone in the roles
			-- they approve, including themselves.
			public.can_approve_assignment (submission, role)
			-- A volunteer's own offer is not written here: it goes through public.place_offer,
			-- which records the expertise they say they can bring to the paper in the same
			-- transaction, so an offer cannot arrive without it (supabase/schemas/offer_expertise.sql).
			-- An editor of the venue claiming a submission nobody is editing yet. See
			-- public.can_claim_editor_role above for why this branch has to exist and
			-- why it is drawn this narrowly; the checks here are the ones the function
			-- cannot make for itself, since it is not told who is being seated.
			or (
				scholar=(
					select
						auth.uid () as "uid"
				)
				and not offer
				and not completed
				and public.can_claim_editor_role (submission, role)
			)
		)
	);

-- The submissions UPDATE policy lets authors edit their submission, but some of it is the
-- seated editor's alone. RLS using-clauses cannot be column-specific, so a BEFORE UPDATE
-- trigger draws the line (mirroring the revoke-update lock on status/completed_at):
--
-- * The author list and payments, which only a priority-0 assigned scholar may change.
-- * The submission type, which set the price the authors paid.
-- * Everything, once the submission is done. Authors may correct its details -- the
--   manuscript IDs, title, expertise, note -- while it is under review, which is when a
--   wrong manuscript ID costs anyone anything; after that the record is the editor's.
--
-- And for everyone: an on-platform predecessor must be another submission at the same
-- venue, since a resubmission chain that crosses venues or loops on itself means nothing.
create or replace function public.enforce_submission_author_edits () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_editor boolean := exists (
		select 1
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = old.id
			and a.scholar = (select auth.uid())
			and a.approved = true
			and r.priority = 0
	);
begin
	-- A co-author linking their account (accept_authorship) or an editor approving a new author
	-- list (_apply_authors), which change nothing else. No client can set this.
	if current_setting('app.linking_author', true) = 'on' then
		return new;
	end if;
	-- Papers reviewed here are numbered by their venue, and submission_people lists their authors.
	if old.hosted and (
		new.externalid is distinct from old.externalid or new.authors is distinct from old.authors
	) then
		raise exception 'The manuscript ID and authors of a paper reviewed here cannot be edited'
			using errcode = 'RR053';
	end if;
	if (
		new.authors is distinct from old.authors
		or new.payments is distinct from old.payments
		or new.transactions is distinct from old.transactions
	) and not _editor then
		raise exception 'Only priority-0 assigned scholars may change the author list';
	end if;
	if new.submission_type is distinct from old.submission_type and not _editor then
		raise exception 'Only the submission''s editor may change its type';
	end if;
	if old.status = 'done' and not _editor and (
		new.externalid is distinct from old.externalid
		or new.previousid is distinct from old.previousid
		or new.previous is distinct from old.previous
		or new.title is distinct from old.title
		or new.expertise is distinct from old.expertise
		or new.note is distinct from old.note
	) then
		raise exception 'This submission is done, so only its editor can change it'
			using errcode = 'RR032';
	end if;
	if new.previous is not null and new.previous is distinct from old.previous and (
		new.previous = old.id
		or not exists (
			select 1 from public.submissions p where p.id = new.previous and p.venue = old.venue
		)
	) then
		raise exception 'A previous submission must be another submission at the same venue';
	end if;
	return new;
end;
$$;

alter function public.enforce_submission_author_edits () OWNER to "postgres";

create or replace trigger enforce_submission_author_edits
before update on public.submissions for each row
execute function public.enforce_submission_author_edits ();

-- A manuscript ID is how editors match a submission to their reviewing system: Check
-- payments and compensation requests both look papers up by it. So when it changes, the
-- submission's seated editors are told the old and new IDs, unless they made the change
-- themselves. Optional (SubmissionIDChanged), like the other notices about a venue's work.
create or replace function public.notify_submission_id_change () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_caller uuid := (select auth.uid());
begin
	if new.externalid is not distinct from old.externalid then
		return new;
	end if;
	insert into public.emails (event, scholar, sender, venue, email, args)
	select
		'SubmissionIDChanged',
		sc.id,
		null,
		new.venue,
		sc.email,
		jsonb_build_array(
			coalesce(nullif(btrim(new.title), ''), 'a submission'),
			coalesce(
				(select nullif(btrim(c.name), '') from public.scholars c where c.id = _caller),
				'Someone'
			),
			old.externalid,
			new.externalid,
			(select coalesce(v.slug, v.id::text) from public.venues v where v.id = new.venue),
			new.id::text
		)
	from (
		select distinct a.scholar
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = new.id
			and a.approved = true
			and r.priority = 0
			and a.scholar is distinct from _caller
	) e
	join public.scholars sc on sc.id = e.scholar
	where sc.email is not null and public.notification_allowed(sc.id, 'SubmissionIDChanged');
	return new;
end;
$$;

alter function public.notify_submission_id_change () OWNER to "postgres";

revoke
execute on function public.notify_submission_id_change ()
from
	public,
	anon,
	authenticated;

create or replace trigger notify_submission_id_change
after update of externalid on public.submissions for each row
execute function public.notify_submission_id_change ();

-- The UPDATE policy above admits the assignee's own row with no limit on columns, because
-- RLS cannot be column-specific -- which let an assignee approve their own offer, complete
-- their own assignment, or move it to another role or submission. So, per column:
--
--   * scholar, role, submission, venue and offer never change after insert. An assignment is
--     about one person in one role on one paper; a different one is a different row.
--   * approved, completed and the decline columns are the approver's to set, under the
--     same rule as everything else an approver does: public.can_approve_assignment. An
--     approver who is also the assignee still passes, so seating oneself keeps working.
--   * preferenceid and compensation_requested_at are the assignee's own, and are the only
--     columns the app writes on its own row.
--
-- Approving a declined offer clears the decline: it is how an approver changes their mind,
-- and the decline-only-offers check would otherwise refuse the approval.
--
-- SECURITY INVOKER and gated on current_user = 'authenticated' on purpose. The SECURITY
-- DEFINER RPCs that write this table (complete_assignment, mark_submission_done,
-- decline_offer) run as postgres and authorize the caller themselves; this guards the one
-- path that has no other check, a client writing the row directly.
create or replace function public.enforce_assignment_updates () RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER
set
	"search_path" to '' as $$
begin
	if new.approved and not old.approved then
		new.declined_at := null;
		new.declined_by := null;
		new.decline_reason := null;
		new.decline_reason_id := null;
	end if;

	if current_user <> 'authenticated' then
		return new;
	end if;

	if (new.scholar, new.role, new.submission, new.venue, new.offer)
		is distinct from (old.scholar, old.role, old.submission, old.venue, old.offer) then
		raise exception 'An assignment''s scholar, role, submission and offer cannot be changed'
			using errcode = 'RR018';
	end if;

	if (new.approved, new.completed, new.declined_at, new.declined_by, new.decline_reason,
			new.decline_reason_id)
		is distinct from (old.approved, old.completed, old.declined_at, old.declined_by, old.decline_reason,
			old.decline_reason_id)
		and not public.can_approve_assignment(old.submission, old.role) then
		raise exception 'Only an approver of this role may approve, complete or decline this assignment'
			using errcode = 'RR018';
	end if;

	return new;
end;
$$;

alter function public.enforce_assignment_updates () OWNER to "postgres";

revoke
execute on function public.enforce_assignment_updates ()
from
	public,
	anon;

create or replace trigger enforce_assignment_updates
before update on public.assignments for each row
execute function public.enforce_assignment_updates ();

-- approved_at is this trigger's alone: whatever a client sends for it is replaced.
create or replace function public.stamp_assignment_approval () returns trigger language plpgsql security invoker
set
	search_path='' as $$
begin
	if not new.approved then
		new.approved_at := null;
	elsif tg_op = 'UPDATE' and old.approved then
		new.approved_at := old.approved_at;
	else
		new.approved_at := now();
	end if;
	-- What someone agreed to lasts as long as the assignment, and only they can say it: no client
	-- writes these two.
	if not new.approved then
		new.confirmed_at := null;
		new.due_at := null;
	elsif current_user = 'authenticated' then
		new.confirmed_at := case when tg_op = 'UPDATE' then old.confirmed_at end;
		new.due_at := case when tg_op = 'UPDATE' then old.due_at end;
	end if;
	return new;
end;
$$;

alter function public.stamp_assignment_approval () OWNER to "postgres";

revoke
execute on function public.stamp_assignment_approval ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger stamp_assignment_approval
before insert or update on public.assignments for each row
execute function public.stamp_assignment_approval ();

-- A volunteer whose offer to review a paper here is approved has as long as the role usually
-- gives; an invitation names its own date. Named to run after stamp_assignment_approval.
create or replace function public.stamp_due_date () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if new.due_at is null and public._invites_reviewers(new.submission) then
		new.due_at := (
			select now() + make_interval(days => r.due_days)
			from public.roles r
			where r.id = new.role and r.priority > 0
		);
	end if;
	return new;
end;
$$;

alter function public.stamp_due_date () OWNER to "postgres";

revoke
execute on function public.stamp_due_date ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger stamp_due_date
before insert or update of approved on public.assignments for each row when (new.approved)
execute function public.stamp_due_date ();

-- _offer_limit: a volunteer's offer limit for a role, and how much of it is used.
--
-- Some volunteers offer to review every submission at a venue, which no one has the expertise
-- for and which mails the role's approvers once per offer. So each volunteer has a
-- budget per role. Every offer counts against it -- pending, approved or declined --
-- while its submission is under review: a declined offer cannot be withdrawn, and
-- counting it is what stops volunteering, being declined and volunteering again elsewhere. A
-- submission marked done gives its offers back.
--
-- The limit is the role's max_offers, a fixed number, so that volunteers offer to review the
-- submissions they are most qualified to review. Null when the role has no limit.
--
-- Owner-only: it answers for any scholar. Clients read their own through
-- public.my_offer_budget; public.enforce_offer_rules reads it as the owner.
create or replace function public._offer_limit (_role uuid, _scholar uuid) returns table (used integer, offer_limit integer) language sql security definer stable
set
	"search_path" to '' as $$
	select
		(
			select count(*)::integer
			from public.assignments a
			join public.submissions s on s.id = a.submission
			where a.role = r.id and a.scholar = _scholar and a.offer and s.status = 'reviewing'
		),
		r.max_offers
	from public.roles r
	where r.id = _role;
$$;

alter function public._offer_limit (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._offer_limit (uuid, uuid)
from
	public,
	anon,
	authenticated;

-- my_offer_budget: the caller's own offer limit for a role, for the submissions page.
create or replace function public.my_offer_budget (_role uuid) returns table (used integer, offer_limit integer) language sql security definer stable
set
	"search_path" to '' as $$
	select b.used, b.offer_limit from public._offer_limit(_role, (select auth.uid())) b;
$$;

alter function public.my_offer_budget (uuid) OWNER to "postgres";

revoke
execute on function public.my_offer_budget (uuid)
from
	public,
	anon;

grant
execute on function public.my_offer_budget (uuid) to authenticated;

-- enforce_offer_rules: what a scholar may volunteer for, checked when the offer is placed.
--
-- The INSERT policy checks only that the volunteer holds the role and that
-- volunteering for the submission is open. The rest was the submissions page's to enforce,
-- so a direct API call could volunteer for a role that takes no offers, on a done
-- submission, on a role that is already full, or twice. This refuses all of those
-- (RR026) and an offer past the volunteer's budget (RR025).
--
-- A trigger rather than a policy clause so that the client can say which rule
-- refused the offer, and rather than a unique index because it checks only new offers:
-- offers placed before these rules existed stay, as noise, and a scholar over budget
-- simply cannot volunteer again until they withdraw enough. The advisory lock serializes
-- one scholar's offers in one role, so two placed at once cannot both fit in the last
-- slot.
--
-- Only offers a scholar places for themselves: whoever may approve the assignment is
-- trusted to seat whom they like, and the service role is not checked.
create or replace function public.enforce_offer_rules () RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
set
	"search_path" to '' as $$
declare
	_role public.roles;
	_budget record;
begin
	if not new.offer
		or new.scholar is distinct from (select auth.uid())
		or public.can_approve_assignment(new.submission, new.role) then
		return new;
	end if;

	perform pg_advisory_xact_lock(hashtextextended(new.scholar::text || new.role::text, 0));

	select * into _role from public.roles where id = new.role;

	-- An inactive venue takes no new offers (#42). Approvers' own assignments returned above:
	-- they staff work already in flight.
	if public.isVenueInactive(_role.venueid) then
		raise exception 'This venue is inactive' using errcode = 'RR028';
	end if;

	if not coalesce(_role.takes_offers, false) then
		raise exception 'This role does not take offers' using errcode = 'RR026';
	end if;

	if not exists (
		select 1 from public.submissions where id = new.submission and status = 'reviewing'
	) then
		raise exception 'This submission is not under review' using errcode = 'RR026';
	end if;

	if exists (
		select 1 from public.assignments
		where submission = new.submission and role = new.role and scholar = new.scholar
	) then
		raise exception 'This scholar already has an offer or assignment in this role' using errcode = 'RR026';
	end if;

	if (
		select count(*) from public.assignments
		where submission = new.submission and role = new.role and approved
	) >= _role.desired_assignments then
		raise exception 'This role is already full on this submission' using errcode = 'RR026';
	end if;

	select * into _budget from public._offer_limit(new.role, new.scholar);
	if _budget.offer_limit is not null and _budget.used >= _budget.offer_limit then
		raise exception 'Offer limit reached' using errcode = 'RR025';
	end if;

	return new;
end;
$$;

alter function public.enforce_offer_rules () OWNER to "postgres";

revoke
execute on function public.enforce_offer_rules ()
from
	public,
	anon;

create or replace trigger enforce_offer_rules
before insert on public.assignments for each row
execute function public.enforce_offer_rules ();

-- decline_offer: an approver answers an offer with no, and says why.
--
-- The SECURITY DEFINER write path for the decline columns; enforce_assignment_updates
-- above refuses them to direct client writes from anyone who cannot approve. Requires a
-- reason because a decline is addressed to a person, and the reason is what makes it a
-- principled answer rather than a door shut in someone's face. The reason is either one of
-- the venue's decline_reasons (_reason_id) or the approver's own words (_reason), never
-- both. Returns what the client needs to send the OfferDeclined notice, including exactly the
-- reason that was stored.
--
-- RR017 when the offer is no longer pending (approved, completed, or already declined),
-- which is the race two approvers answering the same offer would otherwise both win.
create or replace function public.decline_offer (
	_assignment uuid,
	_reason text,
	_reason_id uuid default null
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_a public.assignments;
	_trimmed text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select * into _a from public.assignments where id = _assignment for update;
	if not found then
		raise exception 'Offer not found';
	end if;

	if not public.can_approve_assignment(_a.submission, _a.role)
		or public.isConflicted(_a.submission) then
		raise exception 'You are not authorized to decline this offer';
	end if;

	-- A pending claim (see compensation_requested_at) is answered the same way: it is
	-- also somebody asking an approver for something, and a no needs a reason.
	if not (_a.offer or _a.compensation_requested_at is not null)
		or _a.approved or _a.completed or _a.declined_at is not null then
		raise exception 'This offer is no longer pending' using errcode = 'RR017';
	end if;

	_trimmed := btrim(coalesce(_reason, ''));
	if _reason_id is not null then
		if char_length(_trimmed) > 0 then
			raise exception 'A decline gives the venue''s reason or the approver''s own, not both';
		end if;
		select r.text into _trimmed from public.decline_reasons r
		where r.id = _reason_id and r.venueid = _a.venue;
		if not found then
			raise exception 'That decline reason does not belong to this venue';
		end if;
	else
		if char_length(_trimmed) = 0 then
			raise exception 'A declined offer needs an explanation for the volunteer';
		end if;
		if char_length(_trimmed) > 1000 then
			raise exception 'An explanation must be at most 1000 characters';
		end if;
	end if;

	update public.assignments
	set declined_at = now(), declined_by = _caller, decline_reason = _trimmed,
		decline_reason_id = _reason_id
	where id = _assignment;

	return jsonb_build_object(
		'venue', _a.venue,
		'submission', _a.submission,
		'scholar', _a.scholar,
		'role', _a.role,
		'reason', _trimmed
	);
end;
$$;

alter function public.decline_offer (uuid, text, uuid) OWNER to "postgres";

revoke
execute on function public.decline_offer (uuid, text, uuid)
from
	public,
	anon;

grant
execute on function public.decline_offer (uuid, text, uuid) to authenticated;

-- request_compensation: a scholar says they finished work on a submission and asks to
-- be paid for it.
--
-- Found by the venue's own manuscript ID, because that is what the venue's reviewing
-- system shows the scholar, and scoped to the venue, because manuscript IDs are only
-- unique within one. SECURITY DEFINER because the scholar may not be able to see the
-- submission at all: a backlog submission imported before its editor joined has nobody
-- on the platform who could have seated them, and reviewers in a role without volunteering
-- see nothing they are not assigned to.
--
-- With an assignment already in place, this only stamps compensation_requested_at.
-- Without one, it files a CLAIM: an unapproved, non-offer assignment stamped the same
-- way, which any approver may approve and pay in one step (complete_assignment) or
-- decline with a reason (decline_offer). Filing one requires being an accepted volunteer
-- in the role -- active or not, since this is past work -- and not an author of the
-- submission. On a paper reviewed here only someone assigned in the role can ask, and anyone
-- else is told there is no such submission, so guessing IDs can't show that one exists.
-- A claim cannot be filed in a priority-0 role: an editor seat carries
-- authority over the submission, and editors are paid by marking it done.
--
-- Returns the submission and who to tell: the scholar seated in the role's approving
-- role on the submission, as a new offer tells (offer_notice_recipients); failing that, its
-- priority-0 editors; failing that, the venue's admins. Each tier leaves out the
-- requester and anyone conflicted before asking whether it is empty, so a conflicted
-- approver hands the request on rather than swallowing it. Unlike an offer, a request is
-- pay owed for finished work, so it falls back rather than reaching nobody. Also returns
-- the submission's title, the role's name and the requester's name, for the email.
-- Computed here because the requester cannot see the other assignments that answer it,
-- and often not the submission either.
create or replace function public.request_compensation (_venue uuid, _externalid text, _role uuid) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid;
	_submission uuid;
	_priority integer;
	_a public.assignments;
	_recipients uuid[];
	_title text;
	_role_name text;
	_requester text;
	_tier text;
	_approver_role text;
begin
	_caller := (select auth.uid());
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	select s.id into _submission
	from public.submissions s
	where s.venue = _venue and s.externalid = btrim(coalesce(_externalid, ''))
		and (not s.hosted or exists (
			select 1 from public.assignments a
			where a.submission = s.id and a.role = _role and a.scholar = _caller and a.approved
		));
	if _submission is null then
		raise exception 'No submission with that manuscript ID at this venue'
			using errcode = 'RR020';
	end if;

	if public._review_form(_submission, _role) <> '[]'::jsonb then
		raise exception 'Submitting a review is how to ask in this role' using errcode = 'RR092';
	end if;

	select r.priority into _priority
	from public.roles r
	where r.id = _role and r.venueid = _venue;
	if _priority is null then
		raise exception 'That role does not belong to this venue';
	end if;

	select * into _a
	from public.assignments a
	where a.submission = _submission and a.role = _role and a.scholar = _caller
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		if _a.declined_at is not null then
			raise exception 'This request was declined' using errcode = 'RR022';
		end if;
		update public.assignments
		set compensation_requested_at = coalesce(compensation_requested_at, now())
		where id = _a.id;
	else
		if _priority = 0 then
			raise exception 'Editors are compensated by marking a submission done'
				using errcode = 'RR023';
		end if;

		if not exists (
			select 1
			from public.volunteers v
			where v.roleid = _role
				and v.scholarid = _caller
				and v.accepted = 'accepted'
		) then
			raise exception 'Only volunteers in this role can request compensation for it'
				using errcode = 'RR024';
		end if;

		if exists (
			select 1 from public.submissions s
			where s.id = _submission and _caller = any (s.authors)
		) then
			raise exception 'Authors cannot request compensation for their own submission'
				using errcode = 'RR024';
		end if;

		insert into public.assignments (venue, submission, scholar, role, offer, approved, compensation_requested_at)
		values (_venue, _submission, _caller, _role, false, false, now());
	end if;

	-- The scholar seated in the role's approving role on this submission. Which of the three
	-- tiers answered is returned too, so the email can say whether the request is the
	-- recipient's to handle or only fell to them because nobody closer to it was seated.
	_tier := 'approver';
	select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
	from public.assignments a
	join public.roles target on target.id = _role
	where a.submission = _submission and a.approved and a.role = target.approver
		and a.scholar <> _caller
		and not public._is_recused(_submission, a.scholar);

	-- Failing that, the submission's editors.
	if cardinality(_recipients) = 0 then
		_tier := 'editors';
		select coalesce(array_agg(distinct a.scholar), array[]::uuid[]) into _recipients
		from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority = 0
			and a.scholar <> _caller
			and not public._is_recused(_submission, a.scholar);
	end if;

	-- Failing that, the venue's admins.
	if cardinality(_recipients) = 0 then
		_tier := 'admins';
		select coalesce(array_agg(distinct x.scholar), array[]::uuid[]) into _recipients
		from (
			select unnest(v.admins) as scholar
			from public.venues v
			where v.id = _venue
		) x
		where x.scholar <> _caller
			and not public._is_recused(_submission, x.scholar);
	end if;

	select s.title into _title from public.submissions s where s.id = _submission;
	select r.name into _role_name from public.roles r where r.id = _role;
	select sc.name into _requester from public.scholars sc where sc.id = _caller;
	select ar.name into _approver_role
	from public.roles r
	join public.roles ar on ar.id = r.approver
	where r.id = _role;

	return jsonb_build_object(
		'submission', _submission,
		'recipients', to_jsonb(_recipients),
		'title', _title,
		'role', _role_name,
		'requester', _requester,
		'tier', _tier,
		'approver_role', _approver_role
	);
end;
$$;

alter function public.request_compensation (uuid, text, uuid) OWNER to "postgres";

revoke
execute on function public.request_compensation (uuid, text, uuid)
from
	public,
	anon;

grant
execute on function public.request_compensation (uuid, text, uuid) to authenticated;

grant all on table public.assignments to "anon";

grant all on table public.assignments to "authenticated";

grant all on table public.assignments to "service_role";

alter publication supabase_realtime
add table assignments;

--------------------------------------
-- RPC (authoritative definition from migration 20260804020000_token_event_attribution)
create or replace function public.complete_assignment (
	_assignment_id uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path=public,
	pg_temp as $function$
declare
    _caller uuid;
    _assignment public.assignments;
    _role public.roles;
    _venue public.venues;
    _submission public.submissions;
    _amount integer;
    _available integer;
    _token_ids uuid[];
    _txn_id uuid;
    _mint_txn_id uuid;
    _shortfall integer;
    _mint_purpose text;
    _payment_purpose text;
begin
    _caller := (select auth.uid());
    if _caller is null then
        raise exception 'Authentication required';
    end if;

    -- Locked, so a double click or a close racing a Complete pays once: the second call
    -- waits, then finds it completed.
    select * into _assignment from public.assignments where id = _assignment_id for update;
    if not found then
        raise exception 'Assignment not found';
    end if;
    if _assignment.completed then
        raise exception 'Assignment is already completed';
    end if;
    -- A claim is the one unapproved assignment that may be completed: the scholar has
    -- said the work is done, so approving it and paying for it are one decision, and the
    -- update below records both. That includes a declined claim, which is how an approver
    -- changes their mind -- approving clears the decline (enforce_assignment_updates).
    if not _assignment.approved and _assignment.compensation_requested_at is null then
        raise exception 'Assignment must be approved before it can be completed';
    end if;

    select * into _role from public.roles where id = _assignment.role;
    if not found then
        raise exception 'Role not found';
    end if;

    -- Authorize the caller against the single definition of the rule. The same
    -- three branches are asserted in TypeScript by canApproveAssignment.unit.ts
    -- and in SQL by atomic_crud_rpc.sql, over the same table of cases.
    if not public.can_approve_assignment(_assignment.submission, _assignment.role) then
        raise exception 'You are not authorized to compensate this assignment';
    end if;
    -- Paid for by accepting it, or by withholding it with pay (review_decisions.sql).
    if public._awaits_answer(_assignment_id) then
        raise exception 'Their review has to be accepted or withheld first' using errcode = 'RR094';
    end if;
    -- Where reviews are written here, the review is the work.
    if public._owes_review(_assignment_id) then
        raise exception 'They have not submitted a review' using errcode = 'RR095';
    end if;

    select * into _venue from public.venues where id = _assignment.venue;
    if not found then
        raise exception 'Venue not found';
    end if;

    select * into _submission from public.submissions where id = _assignment.submission;
    if not found then
        raise exception 'Submission not found';
    end if;

    _amount := public._assignment_pay(_assignment_id);
    if _amount is null then
        raise exception 'No compensation amount is configured for this role and submission type';
    end if;

    -- Substitute named placeholders in the localized purpose template.
    -- Supported placeholders: {role}, {title}, {amount}, {shortfall}.
    _payment_purpose := replace(
        replace(_payment_purpose_template, '{role}', _role.name),
        '{title}', _submission.title
    );

    -- How many tokens does the venue actually hold in this currency?
    select count(*) into _available from public.tokens
        where venue = _assignment.venue and currency = _venue.currency;

    if _available < _amount then
        _shortfall := _amount - _available;
        _mint_purpose := replace(
            replace(
                replace(
                    replace(_mint_purpose_template, '{amount}', _amount::text),
                    '{role}', _role.name
                ),
                '{title}', _submission.title
            ),
            '{shortfall}', _shortfall::text
        );

        -- Record a proposed mint so the minter has a pre-explained item to
        -- approve in the venue transactions page.
        insert into public.transactions (
            creator, from_scholar, from_venue, to_scholar, to_venue,
            tokens, currency, purpose, status
        ) values (
            _caller, null, null, null, _assignment.venue,
            array_fill('00000000-0000-0000-0000-000000000000'::uuid, array[_shortfall]),
            _venue.currency, _mint_purpose, 'proposed'
        ) returning id into _mint_txn_id;

        return jsonb_build_object(
            'status', 'insufficient',
            'shortfall', _shortfall,
            'amount', _amount,
            'mint_transaction_id', _mint_txn_id,
            'venue_id', _assignment.venue,
            'venue_title', _venue.title,
            'currency_id', _venue.currency,
            'scholar_id', _assignment.scholar,
            'submission_id', _assignment.submission,
            'role_name', _role.name
        );
    end if;

    -- Attribute the payout to its transaction. Generated up front: the tokens
    -- move before the transaction row exists, and the token_events trigger reads
    -- app.txn at the moment of the write.
    _txn_id := gen_random_uuid();
    perform set_config('app.txn', _txn_id::text, true);

    -- Take the tokens under lock and reassign them to the scholar. The count
    -- above decided whether to propose a mint; this can still come up short if a
    -- concurrent payout holds the rows it counted, which RR003 reports as a
    -- retryable shortfall rather than paying out tokens the venue no longer has.
    _token_ids := public._move_tokens(
        _venue.currency, null, _assignment.venue, _assignment.scholar, null,
        _amount, 'Insufficient tokens to compensate this assignment'
    );

    -- Record the approved transaction.
    insert into public.transactions (
        id, creator, from_scholar, from_venue, to_scholar, to_venue,
        tokens, currency, purpose, status, submission
    ) values (
        _txn_id, _caller, null, _assignment.venue, _assignment.scholar, null,
        _token_ids, _venue.currency, _payment_purpose, 'approved', _assignment.submission
    );

    perform set_config('app.txn', '', true);

    -- Mark the assignment completed, approving a claim along the way.
    update public.assignments set approved = true, completed = true where id = _assignment_id;

    return jsonb_build_object(
        'status', 'transferred',
        'transaction_id', _txn_id,
        'amount', _amount,
        'role_name', _role.name,
        'venue_id', _assignment.venue,
        'scholar_id', _assignment.scholar,
        'submission_id', _assignment.submission
    );
end;
$function$;

-- Pay someone whose work was missed when the submission was closed. Submissions get marked
-- done before a reviewer was added and paid, and paying them afterwards used to mean the
-- review-time path: assign (emailing "you have been assigned"), confirm the scholar agreed,
-- then complete. This records the work and pays for it in one step, and only on a done
-- submission, so during review the normal flow stays the only one.
--
-- An existing unpaid row for the same scholar and role is approved and paid rather than
-- duplicated. Payment is complete_assignment itself, so the reserve check, the proposed mint
-- when the reserve is short, and the payout are the one code path; on a shortfall the row is
-- left approved and unpaid, payable later with Complete, as for any shortfall.
create or replace function public.pay_missed_work (
	_submission uuid,
	_role uuid,
	_scholar uuid,
	_payment_purpose_template text,
	_mint_purpose_template text
) returns jsonb language plpgsql security definer
set
	search_path to '' as $$
declare
	_s public.submissions;
	_r public.roles;
	_a public.assignments;
begin
	if (select auth.uid()) is null then
		raise exception 'Authentication required';
	end if;

	-- Locked, so two calls for the same missed work (a double click) run one after the
	-- other and the second finds the first's paid seat instead of inserting another.
	select * into _s from public.submissions where id = _submission for update;
	if not found then
		raise exception 'Submission not found';
	end if;

	select * into _r from public.roles where id = _role;
	if not found or _r.venueid <> _s.venue then
		raise exception 'That role does not belong to this submission''s venue' using errcode = 'RR033';
	end if;

	if not public.can_approve_assignment(_submission, _role) then
		raise exception 'You cannot approve this role on this submission' using errcode = '42501';
	end if;

	if _s.status <> 'done' then
		raise exception 'This submission is still under review; assign and compensate as usual'
			using errcode = 'RR033';
	end if;

	if _r.priority = 0 then
		raise exception 'Editors are compensated by marking a submission done' using errcode = 'RR023';
	end if;

	if _scholar = any (_s.authors) then
		raise exception 'Authors cannot be paid for work on their own submission' using errcode = 'RR033';
	end if;

	if exists (
		select 1 from public.conflicts c where c.submissionid = _submission and c.scholarid = _scholar
	) then
		raise exception 'This scholar has a conflict with this submission' using errcode = 'RR033';
	end if;

	select * into _a
	from public.assignments
	where submission = _submission and role = _role and scholar = _scholar
	limit 1
	for update;

	if found then
		if _a.completed then
			raise exception 'This work has already been compensated' using errcode = 'RR021';
		end if;
		update public.assignments
		set approved = true, declined_at = null, declined_by = null, decline_reason = null,
			decline_reason_id = null
		where id = _a.id;
	else
		insert into public.assignments (venue, submission, scholar, role, offer, approved)
		values (_s.venue, _submission, _scholar, _role, false, true)
		returning * into _a;
	end if;

	return public.complete_assignment(_a.id, _payment_purpose_template, _mint_purpose_template);
end;
$$;

alter function public.pay_missed_work (uuid, uuid, uuid, text, text) OWNER to "postgres";

revoke
execute on function public.pay_missed_work (uuid, uuid, uuid, text, text)
from
	public,
	anon;

grant
execute on function public.pay_missed_work (uuid, uuid, uuid, text, text) to authenticated;

-- What an assignment pays: its role's amount for the submission's type, or null when none is
-- configured. Every payout and payout total is sized here (complete_assignment,
-- _finish_submission, close_submission, close_submissions, venue_reserve_health) so they
-- cannot disagree.
--
-- A role that shares compensation divides that amount among its approved holders on the
-- submission, paid or not: each gets amount / n, and amount % n of them get one more, so 5
-- tokens between two holders pay 3 and 2. Tokens do not divide, so who gets a leftover token
-- is a coin toss: holders are ranked by assignment id, a random v4 UUID, so each has an equal
-- chance on any submission and over many it evens out. The id rather than a draw at payment
-- time, so that holders paid separately agree on who got it and the shares always add up to
-- the amount. It is sized at payment time, so a holder paid before a co-holder was seated
-- was paid in full; the submission page warns about that.
create or replace function public._assignment_pay_excluding (_assignment uuid, _excluded uuid[]) returns integer language plpgsql security definer stable
set
	search_path to '' as $$
declare
	_a public.assignments;
	_shares boolean;
	_amount integer;
	_n integer;
	_rank integer;
begin
	select * into _a from public.assignments where id = _assignment;
	if not found then
		return null;
	end if;

	select c.amount, r.shares_compensation into _amount, _shares
	from public.roles r
	join public.submissions s on s.id = _a.submission
	left join public.compensation c on c.role = r.id and c.submission_type = s.submission_type
	where r.id = _a.role;

	if _amount is null or not coalesce(_shares, false) then
		return _amount;
	end if;

	select count(*)::integer,
		count(*) filter (where h.id <= _a.id)::integer
	into _n, _rank
	from public.assignments h
	where h.submission = _a.submission and h.role = _a.role and (h.approved or h.id = _a.id)
		and not (h.id = any(coalesce(_excluded, '{}')));

	if _n <= 1 then
		return _amount;
	end if;

	return _amount / _n + case when _rank <= _amount % _n then 1 else 0 end;
end;
$$;

alter function public._assignment_pay_excluding (uuid, uuid[]) OWNER to "postgres";

-- What an assignment would pay once the seats in `_excluded` are gone. close_submission sizes
-- its reserve check with it, because it removes those seats before paying, and in a role whose
-- holders share pay a removed seat no longer takes a share.
revoke
execute on function public._assignment_pay_excluding (uuid, uuid[])
from
	public,
	anon,
	authenticated;

create or replace function public._assignment_pay (_assignment uuid) returns integer language sql security definer stable
set
	search_path to '' as $$
	select public._assignment_pay_excluding(_assignment, '{}');
$$;

alter function public._assignment_pay (uuid) OWNER to "postgres";

revoke
execute on function public._assignment_pay (uuid)
from
	public,
	anon,
	authenticated;
