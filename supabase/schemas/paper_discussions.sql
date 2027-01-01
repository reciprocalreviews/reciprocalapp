-- Opening the discussion among a paper's reviewers (#59, #297), which is the 'reviewers' conversation of
-- paper_messages.sql. Until then there isn't one, so nobody can tell that it is being waited for.
--------------------------------------
-- Schema
create type public.discussion_readiness as enum(
	-- It can open now
	'ready',
	-- Nobody has submitted a review, or the venue waits for all of them and one is outstanding
	'waiting',
	-- The venue keeps reviews separate until a decision, or told one of their writers so
	'separate',
	-- The venue doesn't have them
	'never'
);

alter type public.discussion_readiness OWNER to "postgres";

--------------------------------------
-- Functions
-- What a paper's discussion is waiting for. Null if it has opened, or can't: the paper is reviewed
-- elsewhere, isn't under review, or has nobody who writes reviews.
create or replace function public._discussion_state (_submission uuid) returns public.discussion_readiness language sql security definer stable
set
	search_path='' as $$
	select (case
		when v.discussion_opens = 'never' then 'never'
		when v.reviews_separate or exists (
			select from public.reviews r
			where r.submission = s.id and r.separate
				and (r.assignment is not null or exists (select from public.review_versions x where x.review = r.id))
		) then 'separate'
		when not exists (
			select from public.reviews r where r.submission = s.id and exists (select from public._discussant(s.id, r.scholar))
		) then 'waiting'
		when v.discussion_opens = 'complete' and exists (
			select from public.assignments a
			where a.submission = s.id and a.approved and not public._is_recused(s.id, a.scholar)
				and (public._owes_review(a.id) or exists (
					select from public.reviews r
					cross join lateral public._review_decision(r.id) d
					where r.assignment = a.id and d.outcome = 'returned'
				))
		) then 'waiting'
		else 'ready'
	end)::public.discussion_readiness
	from public.submissions s
	join public.venues v on v.id = s.venue
	where s.id = _submission and s.hosted and s.status = 'reviewing' and s.stage = 'checked'
		and not exists (select from public.paper_conversations c where c.submission = s.id and c.kind = 'reviewers')
		and exists (select from public.roles r where r.venueid = v.id and public._review_form(s.id, r.id) <> '[]'::jsonb);
$$;

alter function public._discussion_state (uuid) OWNER to "postgres";

revoke
execute on function public._discussion_state (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- discussion_state: the same, for the paper's editors. Null for anyone else, since it says something of
-- who has submitted.
create or replace function public.discussion_state (_submission uuid) returns public.discussion_readiness language sql security definer stable
set
	search_path='' as $$
	select case when public._handles_paper(_submission, (select auth.uid()), null) then public._discussion_state(_submission) end;
$$;

alter function public.discussion_state (uuid) OWNER to "postgres";

revoke
execute on function public.discussion_state (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.discussion_state (uuid) to authenticated;

-- Open it, and tell each reviewer who can read it, but for whoever's doing opened it: they are there.
create or replace function public._open_discussion (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
begin
	insert into public.paper_conversations (submission, kind) values (_submission, 'reviewers')
	on conflict do nothing returning id into _id;
	if _id is null then
		return;
	end if;
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'DiscussionOpened', sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text, _id::text)
	from public.submissions s
	join public.venues v on v.id = s.venue
	join public.scholars sc on sc.id in (select r.scholar from public.reviews r where r.submission = s.id) and sc.email is not null
	where s.id = _submission and sc.id is distinct from (select auth.uid())
		and public._side_in(_id, sc.id) = 'reviewer' and public.notification_allowed(sc.id, 'DiscussionOpened');
end;
$$;

alter function public._open_discussion (uuid) OWNER to "postgres";

revoke
execute on function public._open_discussion (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- open_discussion: for an editor, where the venue leaves it to them, or when it was ready before the
-- venue's setting was.
create or replace function public.open_discussion (_submission uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	perform from public.submissions where id = _submission for no key update;
	if public.discussion_state(_submission) is distinct from 'ready' then
		raise exception 'This discussion cannot be opened' using errcode = 'RR099';
	end if;
	perform public._open_discussion(_submission);
end;
$$;

alter function public.open_discussion (uuid) OWNER to "postgres";

revoke
execute on function public.open_discussion (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.open_discussion (uuid) to authenticated;

-- A discussion opens by itself when a review is submitted or answered, or someone who owed one leaves,
-- unless the venue leaves it to editors. Checked when the transaction ends, because closing a paper
-- also takes people off it. The lock is so that the last two to submit can't each miss the other.
create or replace function public.consider_discussion () returns trigger language plpgsql security definer
set
	search_path='' as $$
declare
	_paper uuid;
begin
	if tg_table_name = 'assignments' then
		_paper := old.submission;
	else
		select r.submission into _paper from public.reviews r where r.id = new.review;
	end if;
	perform from public.submissions s
	join public.venues v on v.id = s.venue and v.discussion_opens in ('submitted', 'complete')
	where s.id = _paper and s.hosted
	for no key update of s;
	if found and public._discussion_state(_paper) = 'ready' then
		perform public._open_discussion(_paper);
	end if;
	return null;
end;
$$;

alter function public.consider_discussion () OWNER to "postgres";

revoke
execute on function public.consider_discussion ()
from
	public,
	anon,
	authenticated,
	service_role;

create constraint trigger consider_discussion
after insert on public.review_versions
deferrable initially deferred for each row
execute function public.consider_discussion ();

create constraint trigger consider_discussion
after insert on public.review_decisions
deferrable initially deferred for each row
execute function public.consider_discussion ();

create constraint trigger consider_discussion
after delete or update of approved on public.assignments
deferrable initially deferred for each row when (old.approved)
execute function public.consider_discussion ();

-- conversation_revisions: when reviews were revised since the discussion opened, for whoever is in it
-- and may read the review (public.paper_reviews), which says whose it is as far as they may know.
create or replace function public.conversation_revisions (_conversation uuid) returns table (
	review uuid,
	version integer,
	mine boolean,
	writer uuid,
	role_name text,
	label_set public.reviewer_label_set,
	label_item integer,
	submitted_at timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select p.id, v.version, coalesce(p.scholar = (select auth.uid()), false), p.scholar, p.role_name, p.label_set, p.label_item, v.submitted_at
	from public.paper_conversations c
	cross join lateral public.paper_reviews(c.submission) p
	join public.review_versions v on v.review = p.id and v.version > 1 and v.submitted_at > c.created_at
	where c.id = _conversation and c.kind = 'reviewers' and public._in_conversation(c.id, (select auth.uid()))
	order by v.submitted_at, v.id;
$$;

alter function public.conversation_revisions (uuid) OWNER to "postgres";

revoke
execute on function public.conversation_revisions (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.conversation_revisions (uuid) to authenticated;
