--------------------------------------
-- Offer expertise: what a volunteer says they can evaluate in one submission.
--
-- An offer to review used to be a single click, so an approver deciding between volunteers
-- learned nothing about why any of them fit the paper. Offering now asks the venue's
-- question ("What topical and/or methods expertise do you believe you can evaluate for this
-- submission?" unless the venue rewords it, venues.offer_expertise_prompt) and requires an
-- answer.
--
-- A table of its own rather than a column on assignments: in open review a submission's
-- authors can read its approved assignment rows, and what a volunteer told the approvers
-- about themselves is between them. This table is readable only by the volunteer and by
-- whoever may approve the assignment, and is written only by public.place_offer, so an
-- offer and its answer always arrive together. Withdrawing an offer deletes its assignment,
-- which takes the answer with it.
create table if not exists public.offer_expertise (
	-- The offer this answers: an assignment placed with offer = true.
	assignment uuid not null,
	-- The volunteer's answer, in their own words.
	expertise text not null constraint offer_expertise_expertise_check check (char_length(btrim(expertise)) between 1 and 1000),
	-- When the offer was made.
	created_at timestamp with time zone default now() not null
);

alter table public.offer_expertise OWNER to "postgres";

alter table only public.offer_expertise
add constraint "offer_expertise_pkey" primary key ("assignment");

alter table only public.offer_expertise
add constraint "offer_expertise_assignment_fkey" foreign KEY ("assignment") references public.assignments ("id") on delete cascade;

alter table public.offer_expertise ENABLE row LEVEL SECURITY;

revoke all on table public.offer_expertise
from
	anon,
	authenticated;

grant
select
	on table public.offer_expertise to authenticated;

grant all on table public.offer_expertise to "service_role";

-- The volunteer who made the offer, and whoever may answer it. The subquery reads
-- assignments under its own policy, which already shows a row to both of them.
create policy "volunteers and approvers can read offer expertise" on public.offer_expertise for
select
	to authenticated using (
		exists (
			select
				1
			from
				public.assignments a
			where
				a.id=offer_expertise.assignment
				and (
					a.scholar=(
						select
							auth.uid ()
					)
					or public.can_approve_assignment (a.submission, a.role)
				)
		)
	);

-- place_offer: a volunteer offers to review a submission in a role, saying what they can
-- evaluate in it. The only way an offer is made: the assignments INSERT policy no longer
-- admits a volunteer's own offer, so none can arrive without its answer.
--
-- SECURITY DEFINER, so it re-implements what that policy branch checked: the caller is an
-- accepted, active volunteer in the role, at the submission's venue, and the submission is
-- open to volunteers. Everything else about placing an offer -- the role takes offers, the
-- submission is under review, the venue is active, no duplicate, the role is not full, the
-- volunteer is within their offer limit -- is public.enforce_offer_rules, which still fires
-- on the insert below and still sees the caller through auth.uid().
create or replace function public.place_offer (
	_submission uuid,
	_role uuid,
	_expertise text,
	_preference uuid default null
) returns uuid language plpgsql security definer
set
	search_path to '' as $$
declare
	_caller uuid := (select auth.uid());
	_venue uuid;
	_id uuid;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;

	if coalesce(btrim(_expertise), '') = '' then
		raise exception 'Say what you can evaluate in this submission' using errcode = 'RR031';
	end if;

	select s.venue into _venue from public.submissions s where s.id = _submission;
	if _venue is null then
		raise exception 'Submission not found';
	end if;

	if not exists (
		select 1
		from public.volunteers v
		join public.roles r on r.id = v.roleid
		where v.roleid = _role and r.venueid = _venue and v.scholarid = _caller
			and v.active and v.accepted = 'accepted'
	) then
		raise exception 'You do not volunteer in this role' using errcode = '42501';
	end if;

	if public.submission_offers_closed(_submission) then
		raise exception 'This submission is not open to volunteers' using errcode = 'RR026';
	end if;

	if _preference is not null and not exists (
		select 1 from public.preference_levels p where p.id = _preference and p.venueid = _venue
	) then
		raise exception 'That preference level does not belong to this venue';
	end if;

	insert into public.assignments (venue, submission, scholar, role, offer, approved, preferenceid)
	values (_venue, _submission, _caller, _role, true, false, _preference)
	returning id into _id;

	insert into public.offer_expertise (assignment, expertise)
	values (_id, btrim(_expertise));

	return _id;
end;
$$;

alter function public.place_offer (uuid, uuid, text, uuid) OWNER to "postgres";

revoke
execute on function public.place_offer (uuid, uuid, text, uuid)
from
	public,
	anon;

grant
execute on function public.place_offer (uuid, uuid, text, uuid) to authenticated;
