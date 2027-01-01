-- A discussion among a paper's reviewers who have submitted, and its editors (#297).

create type public.discussion_opening as enum('submitted', 'complete', 'editor', 'never');

alter type public.discussion_opening OWNER to "postgres";

alter table public.venues
add column discussion_opens public.discussion_opening default 'submitted' not null;

grant
update (discussion_opens) on public.venues to authenticated;

create unique index paper_conversations_reviewers_index on public.paper_conversations using btree (submission)
where
	kind='reviewers';

alter table public.paper_messages
add column label uuid default null references public.reviewer_labels (id) on delete set null,
add column named boolean not null default false,
add column hidden_at timestamp with time zone default null;

create index paper_messages_label_index on public.paper_messages using btree (label);

-- The review that lets someone into the discussion among a paper's reviewers: submitted, by someone
-- still assigned, that no editor has withheld, and that they weren't told would be kept separate until
-- a decision. None if they aren't in it. It says what the others call them.
create or replace function public._discussant (_submission uuid, _scholar uuid) returns setof public.reviews language sql security definer stable
set
	search_path='' as $$
	select r.* from public.reviews r
	join public.assignments a on a.id = r.assignment and a.approved
	where r.submission = _submission and r.scholar = _scholar and not r.separate
		and not public._is_recused(_submission, _scholar)
		and exists (select from public.review_versions v where v.review = r.id)
		and not exists (select from public._review_decision(r.id) d where d.outcome = 'withheld')
	order by r.created_at, r.id limit 1;
$$;

alter function public._discussant (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._discussant (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public._side_in (_conversation uuid, _scholar uuid) returns public.paper_message_side language sql security definer stable
set
	search_path='' as $$
	select (case
		when c.kind = 'authors' and _scholar = any (s.authors) then 'author'
		when c.kind = 'authors' then case when public._answers_authors(c.submission, _scholar) then 'editor' end
		when c.kind = 'reviewers' and exists (select from public._discussant(c.submission, _scholar)) then 'reviewer'
		when public._reviewer_in(c.id, _scholar) then 'reviewer'
		when public._handles_paper(c.submission, _scholar, c.role) then 'editor'
	end)::public.paper_message_side
	from public.paper_conversations c
	join public.submissions s on s.id = c.submission and s.hosted
	where c.id = _conversation;
$$;

create or replace function public._conversation_open (_conversation uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission
		where c.id = _conversation and s.hosted and s.stage <> 'withdrawn'
			and (c.kind = 'authors' or (s.status = 'reviewing' and s.stage <> 'rejected'
				and (c.kind in ('editors', 'reviewers') or public._reviewer_in(c.id, c.reviewer))))
	);
$$;

create or replace function public._unread_messages (_conversation uuid, _scholar uuid) returns integer language sql security definer stable
set
	search_path='' as $$
	select count(*)::integer from public.paper_messages m
	where m.conversation = _conversation and m.writer is distinct from _scholar and m.withdrawn_at is null
		and (m.hidden_at is null or public._side_in(_conversation, _scholar) = 'editor')
		and m.created_at > coalesce((
			select r.read_to from public.paper_message_reads r
			where r.conversation = _conversation and r.scholar = _scholar
		), '-infinity');
$$;

-- These return more than they did.
drop function public.my_conversations (uuid);

drop function public.conversation_messages (uuid);

-- The conversations about a paper that the caller is in. A private one that hasn't begun is listed only
-- while someone can write in it. The reviewer is named to editors and to themselves. Among reviewers,
-- the role, label and `named` are the caller's own: how the others see them.
create or replace function public.my_conversations (_submission uuid) returns table (
	id uuid,
	kind public.paper_conversation_kind,
	side public.paper_message_side,
	reviewer uuid,
	role_name text,
	label_set public.reviewer_label_set,
	label_item integer,
	named boolean,
	open boolean,
	messages integer,
	unread integer,
	latest timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select c.id, c.kind,
		w.side,
		c.reviewer, coalesce(r.name, c.role_name, mine.role_name), l.label_set, l.item, coalesce(mine.named and v.reviewers_named, false), o.open, m.count, public._unread_messages(c.id, (select auth.uid())), m.latest
	from public.paper_conversations c
	join public.submissions s on s.id = c.submission
	join public.venues v on v.id = s.venue
	left join public.roles r on r.id = c.role
	cross join lateral (select public._side_in(c.id, (select auth.uid())) as side) w
	left join lateral public._discussant(c.submission, (select auth.uid())) mine on c.kind = 'reviewers' and w.side = 'reviewer'
	left join public.reviewer_labels l on l.id = coalesce(c.label, mine.label)
	cross join lateral (select public._conversation_open(c.id) as open) o
	cross join lateral (
		select count(*)::integer as count, max(p.created_at) as latest from public.paper_messages p where p.conversation = c.id
	) m
	where c.submission = _submission and w.side is not null
		and (o.open or m.count > 0)
	order by c.kind, r.priority, c.created_at, c.id;
$$;

alter function public.my_conversations (uuid) OWNER to "postgres";

revoke
execute on function public.my_conversations (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.my_conversations (uuid) to authenticated;

-- What was said in a conversation, oldest first. Editors are known to a reviewer only by their role, and
-- reviewers to each other by their label, or also by name if both they and their venue allow it.
create or replace function public.conversation_messages (_conversation uuid) returns table (
	id uuid,
	mine boolean,
	side public.paper_message_side,
	writer uuid,
	role_name text,
	label_set public.reviewer_label_set,
	label_item integer,
	body text,
	created_at timestamp with time zone,
	edited_at timestamp with time zone,
	withdrawn boolean,
	hidden boolean,
	editable boolean
) language sql security definer stable
set
	search_path='' as $$
	select m.id, w.mine, m.side,
		case when w.mine or w.editor or m.side = 'author' or (m.named and v.reviewers_named) then m.writer end,
		m.role_name,
		case when m.side = 'reviewer' then l.label_set end,
		case when m.side = 'reviewer' then l.item end,
		case when (m.withdrawn_at is null and m.hidden_at is null) or w.mine or w.editor then m.body else '' end,
		m.created_at, m.edited_at, m.withdrawn_at is not null, m.hidden_at is not null,
		w.mine and m.withdrawn_at is null and m.created_at > now() - interval '15 minutes' and public._conversation_open(c.id)
	from public.paper_messages m
	join public.paper_conversations c on c.id = m.conversation
	join public.submissions s on s.id = c.submission
	join public.venues v on v.id = s.venue
	left join public.reviewer_labels l on l.id = coalesce(m.label, c.label)
	cross join lateral (
		select coalesce(m.writer = (select auth.uid()), false) as mine,
			public._side_in(c.id, (select auth.uid())) = 'editor' as editor
	) w
	where c.id = _conversation and public._in_conversation(c.id, (select auth.uid()))
	order by m.created_at, m.id;
$$;

alter function public.conversation_messages (uuid) OWNER to "postgres";

revoke
execute on function public.conversation_messages (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.conversation_messages (uuid) to authenticated;

create or replace function public.post_message (_conversation uuid, _body text) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_c public.paper_conversations := public._write_in(_conversation);
	_me uuid := (select auth.uid());
	_side public.paper_message_side := public._side_in(_conversation, _me);
	_review public.reviews;
	_id uuid;
begin
	if _c.kind = 'reviewers' and _side = 'reviewer' then
		select * into _review from public._discussant(_c.submission, _me);
	end if;
	insert into public.paper_messages (conversation, writer, side, label, named, role_name, body)
	values (
		_conversation, _me,
		_side, _review.label, coalesce(_review.named and (
			select v.reviewers_named from public.submissions s join public.venues v on v.id = s.venue where s.id = _c.submission
		), false),
		case _side when 'reviewer' then coalesce((select r.name from public.roles r where r.id = coalesce(_c.role, _review.role)), _c.role_name, _review.role_name) when 'editor' then coalesce((
			-- The most senior role they hold on the paper that makes them one of its editors
			select held.name from public.assignments a
			join public.roles held on held.id = a.role
			where a.submission = _c.submission and a.scholar = _me and a.approved
				and (held.priority = 0 or exists (select from public.roles target where target.approver = held.id))
			order by held.priority limit 1
		), (
			-- Someone answering the authors of a paper that has no editor yet
			select r.name from public.volunteers h
			join public.roles r on r.id = h.roleid
			where _c.kind = 'authors' and h.scholarid = _me and h.accepted = 'accepted' and r.venueid = (select s.venue from public.submissions s where s.id = _c.submission) and r.priority = 0
			limit 1
		)) end,
		_body
	) returning id into _id;
	return _id;
end;
$$;

-- hide_message: an editor hides what a reviewer wrote from the other reviewers, or shows it again. Its
-- writer and the editors still read it, and its words never change. Works once the paper has left
-- review, since it can still be read then.
create or replace function public.hide_message (_message uuid, _hide boolean) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	update public.paper_messages m set hidden_at = case when _hide then coalesce(m.hidden_at, now()) end
	from public.paper_conversations c
	where m.id = _message and c.id = m.conversation and c.kind = 'reviewers' and m.side = 'reviewer'
		and public._side_in(c.id, (select auth.uid())) = 'editor';
	if not found then
		raise exception 'There is no such message' using errcode = 'RR096';
	end if;
end;
$$;

alter function public.hide_message (uuid, boolean) OWNER to "postgres";

revoke
execute on function public.hide_message (uuid, boolean)
from
	public,
	anon,
	service_role;

grant
execute on function public.hide_message (uuid, boolean) to authenticated;

create or replace function public._told_about (_conversation uuid) returns table (scholar uuid) language sql security definer stable
set
	search_path='' as $$
	with this as (
		select c.*, (
			select i.inviter from public.review_invitations i
			where i.submission = c.submission and i.role = c.role and i.scholar = c.reviewer and i.status = 'accepted'
				and public._handles_paper(c.submission, i.inviter, c.role)
			order by i.created_at desc limit 1
		) as inviter
		from public.paper_conversations c where c.id = _conversation
	), seats as (
		select a.scholar, held.priority
		from this t
		join public.assignments a on a.submission = t.submission and a.approved
		join public.roles held on held.id = a.role
		where not public._is_recused(t.submission, a.scholar) and (held.priority = 0
			or (t.kind in ('editors', 'reviewers') and exists (select from public.roles target where target.approver = held.id)))
	), told as (
		select t.reviewer as scholar from this t
		union select t.inviter from this t
		union select m.writer from public.paper_messages m where m.conversation = _conversation
		union select s.scholar from seats s where (select t.inviter from this t) is null
		union
		select r.scholar
		from this t
		join public.reviews r on r.submission = t.submission
		where t.kind = 'reviewers'
		union
		select unnest(s.authors)
		from this t
		join public.submissions s on s.id = t.submission
		where t.kind = 'authors'
		union
		-- Whoever could take on a paper that has no editor, as public._tell_handlers
		select h.scholarid
		from this t
		join public.submissions s on s.id = t.submission
		join public.roles r on r.venueid = s.venue and r.priority = 0
		join public.volunteers h on h.roleid = r.id and h.active and h.accepted = 'accepted'
		where t.kind = 'authors' and not exists (select from seats)
		union
		select unnest(v.admins)
		from this t
		join public.submissions s on s.id = t.submission
		join public.venues v on v.id = s.venue
		where t.inviter is null and not exists (select from seats x where x.priority = 0)
	)
	select told.scholar from told where told.scholar is not null and public._in_conversation(_conversation, told.scholar);
$$;

create or replace function private.tell_conversations () returns void language plpgsql security definer
set
	search_path='' as $$
begin
	with due as (
		update public.paper_messages set told = true
		where not told and created_at < now() - interval '5 minutes'
		returning conversation, writer, created_at, withdrawn_at, hidden_at
	), waiting as (
		select w.conversation, p.scholar, max(w.created_at) as latest
		from due w
		cross join lateral public._told_about(w.conversation) p
		left join public.paper_message_reads r on r.conversation = w.conversation and r.scholar = p.scholar
		where w.withdrawn_at is null and p.scholar is distinct from w.writer
			and (w.hidden_at is null or public._side_in(w.conversation, p.scholar) = 'editor')
			and w.created_at > coalesce(r.read_to, '-infinity')
			-- Whatever they were last told about, they have read, or it was withdrawn.
			and not exists (
				select from public.paper_messages m
				where m.conversation = w.conversation and m.writer is distinct from p.scholar and m.withdrawn_at is null
					and m.created_at > coalesce(r.read_to, '-infinity') and m.created_at <= r.told_to
			)
		group by w.conversation, p.scholar
	), remembered as (
		insert into public.paper_message_reads (conversation, scholar, told_to)
		select conversation, scholar, latest from waiting
		on conflict (conversation, scholar) do update set told_to = excluded.told_to
	), events as (
		select w.conversation, w.scholar, case
			when c.kind = 'editors' then 'MessageAmongEditors'
			when c.kind = 'reviewers' then 'MessageAmongReviewers'
			when c.kind = 'authors' then case public._side_in(c.id, w.scholar) when 'author' then 'MessageToAuthors' else 'MessageFromAuthors' end
			when c.reviewer = w.scholar then 'MessageToReviewer'
			else 'MessageFromReviewer'
		end as event
		from waiting w join public.paper_conversations c on c.id = w.conversation
	)
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select e.event, sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, v.title, coalesce(v.slug, v.id::text), s.id::text, c.id::text)
	from events e
	join public.scholars sc on sc.id = e.scholar and sc.email is not null
	join public.paper_conversations c on c.id = e.conversation
	join public.submissions s on s.id = c.submission
	join public.venues v on v.id = s.venue
	where public.notification_allowed(sc.id, e.event);
end;
$$;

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

-- Two new emails that venues can word, and one choice about both.
insert into public.email_templates (event, template) values
	('AccessibleVersionAdded', 'AccessibleVersionAdded'),
	('AccessibleVersionRequested', 'AccessibleVersionRequested'),
	('AssignmentApproved', 'AssignmentApproved'),
	('AssignmentClosedUnpaid', 'AssignmentClosedUnpaid'),
	('AssignmentRemoved', 'AssignmentRemoved'),
	('AuthorChangeApproved', 'AuthorChangeApproved'),
	('AuthorChangeDeclined', 'AuthorChangeDeclined'),
	('AuthorChangeProposed', 'AuthorChangeProposed'),
	('AuthorChangeRequested', 'AuthorChangeRequested'),
	('AuthorDisowned', 'AuthorDisowned'),
	('AuthorInvited', 'AuthorInvited'),
	('AuthorIsAssigned', 'AuthorIsAssigned'),
	('AuthorLinked', 'AuthorLinked'),
	('AuthorListed', 'AuthorListed'),
	('AuthorRemoved', 'AuthorRemoved'),
	('CallForVolunteers', 'CallForVolunteers'),
	('ClaimDeclined', 'ClaimDeclined'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationPending'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('DiscussionOpened', 'DiscussionOpened'),
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteDeclined'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('MessageFromAuthors', 'MessageFromAuthors'),
	('MessageFromReviewer', 'MessageFromReviewer'),
	('MessageToAuthors', 'MessageToAuthors'),
	('MessageToReviewer', 'MessageToReviewer'),
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('OfferDeclined', 'OfferDeclined'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
	('ReviewDueSoon', 'ReviewDueSoon'),
	('ReviewerConflicted', 'ReviewerConflicted'),
	('ReviewInvitationAccepted', 'ReviewInvitationAccepted'),
	('ReviewInvitationCancelled', 'ReviewInvitationCancelled'),
	('ReviewInvitationDeclined', 'ReviewInvitationDeclined'),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewOverdue', 'ReviewOverdue'),
	('ReviewOverdueToEditors', 'ReviewOverdueToEditors'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('ReviewReturned', 'ReviewReturned'),
	('ReviewRevised', 'ReviewRevised'),
	('ReviewSubmitted', 'ReviewSubmitted'),
	('ReviewWithheld', 'ReviewWithheld'),
	('RoleDeleted', 'RoleDeleted'),
	('RoleEnrolled', 'RoleEnrolled'),
	('RoleInvite', 'RoleInvite'),
	('RolePriorityChanged', 'RolePriorityChanged'),
	('RoleRemoved', 'RoleRemoved'),
	('SubmissionAssignedEditor', 'SubmissionAssignedEditor'),
	('SubmissionCharged', 'SubmissionCharged'),
	('SubmissionChargeNudge', 'SubmissionChargeNudge'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionEditorConflicted'),
	('SubmissionHandedOff', 'SubmissionHandedOff'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionNeedsEditor'),
	('SubmissionRefunded', 'SubmissionRefunded'),
	('SubmissionsAssigned', 'SubmissionsAssigned'),
	('SubmissionsAssignedEditor', 'SubmissionsAssignedEditor'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('ThanksDeclined', 'ThanksDeclined'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionDeclinedVenue', 'TransactionDeclinedVenue'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueAddressChanged', 'VenueAddressChanged'),
	('VenueAdminAdded', 'VenueAdminAdded'),
	('VenueAdminRemoved', 'VenueAdminRemoved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueOutOfTokens', 'VenueOutOfTokens'),
	('VenueReactivated', 'VenueReactivated'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerResumed'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment'),
	('WorkCompensated', 'WorkCompensated')
on conflict (event) do update set template = excluded.template;

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DiscussionOpened', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'MessageFromAuthors', 'MessageFromReviewer', 'MessageToAuthors', 'MessageToReviewer', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');

insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('CallForVolunteers', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('InviteAccepted', true),
	('MessageAmongEditors', true),
	('MessageAmongReviewers', true),
	('NewOffer', true),
	('NewVolunteer', true),
	('ProposalSupported', true),
	('SubmissionClaimed', true),
	('SubmissionDone', true),
	('SubmissionIDChanged', true),
	('SubmissionsNeedEditors', true),
	('SubmissionsReady', true),
	('ThanksPendingReview', true),
	('ThanksReceived', true),
	('ThanksShared', true),
	('TokensMinted', false),
	('TokensReceived', true),
	('TransactionApproved', true),
	('TransactionsPending', true),
	('UnmatchedNameJoined', true),
	('VenueApproved', true),
	('VenueDeactivated', true),
	('VolunteerDigest', true),
	('VolunteerPaused', false)
on conflict (key) do update set default_on = excluded.default_on;

insert into public.optional_emails (event, preference) values
	('AvailabilityReminder', 'AvailabilityReminder'),
	('CallForVolunteers', 'CallForVolunteers'),
	('CompensationChanged', 'CompensationChanged'),
	('CompensationPending', 'CompensationRequested'),
	('CompensationRequested', 'CompensationRequested'),
	('CompensationRequestedToAdmins', 'CompensationRequested'),
	('CompensationRequestedToEditors', 'CompensationRequested'),
	('ConflictDeclared', 'ConflictDeclared'),
	('CurrencyDigest', 'CurrencyDigest'),
	('DiscussionOpened', 'MessageAmongReviewers'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('MessageAmongEditors', 'MessageAmongEditors'),
	('MessageAmongReviewers', 'MessageAmongReviewers'),
	('NewOffer', 'NewOffer'),
	('NewVolunteer', 'NewVolunteer'),
	('ProposalDeclined', 'VenueApproved'),
	('ProposalSupported', 'ProposalSupported'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	('SubmissionEditorConflicted', 'SubmissionsNeedEditors'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionsNeedEditors'),
	('SubmissionsNeedEditors', 'SubmissionsNeedEditors'),
	('SubmissionsReady', 'SubmissionsReady'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	('TransactionsPending', 'TransactionsPending'),
	('UnmatchedNameJoined', 'UnmatchedNameJoined'),
	('VenueApproved', 'VenueApproved'),
	('VenueDeactivated', 'VenueDeactivated'),
	('VenueReactivated', 'VenueDeactivated'),
	('VolunteerDigest', 'VolunteerDigest'),
	('VolunteerPaused', 'VolunteerPaused'),
	('VolunteerResumed', 'VolunteerPaused')
on conflict (event) do update set preference = excluded.preference;

delete from public.optional_emails where event not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'DiscussionOpened', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerDigest', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'MessageAmongEditors', 'MessageAmongReviewers', 'NewOffer', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionIDChanged', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerDigest', 'VolunteerPaused');
