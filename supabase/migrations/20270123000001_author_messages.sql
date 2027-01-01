-- A conversation between a paper's authors and its editors (#297).

create unique index paper_conversations_authors_index on public.paper_conversations using btree (submission)
where
	kind='authors';

-- Whether someone answers a paper's authors: an editor of it, or anyone who could be while it has none
-- (as public._tell_handlers), and only if they may know who the authors are. That last part is the rule
-- of public.can_see_submission_authors, asked about anyone rather than the caller.
create or replace function public._answers_authors (_submission uuid, _scholar uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	with this as (
		select s.id, _scholar = any (v.admins) as admin, exists (
			select from public.volunteers h
			join public.roles r on r.id = h.roleid
			where h.scholarid = _scholar and h.accepted = 'accepted' and r.venueid = s.venue and r.priority = 0
		) as top
		from public.submissions s
		join public.venues v on v.id = s.venue
		where s.id = _submission
	)
	select exists (
		select from this t
		where not public._is_recused(_submission, _scholar)
			and (public._handles_paper(_submission, _scholar, null) or (t.top and not exists (
				select from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = _submission and a.approved and r.priority = 0
					and not public._is_recused(_submission, a.scholar)
			)))
			and (t.admin or t.top or not exists (
				select from public.assignments a
				join public.roles r on r.id = a.role
				where a.submission = _submission and a.scholar = _scholar and a.approved and r.anonymous_authors
			))
	);
$$;

alter function public._answers_authors (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._answers_authors (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- How someone takes part in a conversation, or null if they aren't in it. An author of a paper is only
-- ever that, whatever else they are.
create or replace function public._side_in (_conversation uuid, _scholar uuid) returns public.paper_message_side language sql security definer stable
set
	search_path='' as $$
	select (case
		when c.kind = 'authors' and _scholar = any (s.authors) then 'author'
		when c.kind = 'authors' then case when public._answers_authors(c.submission, _scholar) then 'editor' end
		when public._reviewer_in(c.id, _scholar) then 'reviewer'
		when public._handles_paper(c.submission, _scholar, c.role) then 'editor'
	end)::public.paper_message_side
	from public.paper_conversations c
	join public.submissions s on s.id = c.submission and s.hosted
	where c.id = _conversation;
$$;

alter function public._side_in (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._side_in (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

create or replace function public._in_conversation (_conversation uuid, _scholar uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select public._side_in(_conversation, _scholar) is not null;
$$;

create or replace function public._conversation_open (_conversation uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission
		where c.id = _conversation and s.hosted and s.stage <> 'withdrawn'
			and (c.kind = 'authors' or (s.status = 'reviewing' and s.stage <> 'rejected'
				and (c.kind = 'editors' or public._reviewer_in(c.id, c.reviewer))))
	);
$$;

create or replace function public.start_editors_conversation () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	insert into public.paper_conversations (submission, kind) values (new.id, 'editors'), (new.id, 'authors')
	on conflict do nothing;
	return null;
end;
$$;

create or replace function public.my_conversations (_submission uuid) returns table (
	id uuid,
	kind public.paper_conversation_kind,
	side public.paper_message_side,
	reviewer uuid,
	role_name text,
	label_set public.reviewer_label_set,
	label_item integer,
	open boolean,
	messages integer,
	unread integer,
	latest timestamp with time zone
) language sql security definer stable
set
	search_path='' as $$
	select c.id, c.kind,
		w.side,
		c.reviewer, coalesce(r.name, c.role_name), l.label_set, l.item, o.open, m.count, public._unread_messages(c.id, (select auth.uid())), m.latest
	from public.paper_conversations c
	left join public.roles r on r.id = c.role
	left join public.reviewer_labels l on l.id = c.label
	cross join lateral (select public._side_in(c.id, (select auth.uid())) as side) w
	cross join lateral (select public._conversation_open(c.id) as open) o
	cross join lateral (
		select count(*)::integer as count, max(p.created_at) as latest from public.paper_messages p where p.conversation = c.id
	) m
	where c.submission = _submission and w.side is not null
		and (o.open or m.count > 0)
	order by c.kind, r.priority, c.created_at, c.id;
$$;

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
	editable boolean
) language sql security definer stable
set
	search_path='' as $$
	select m.id, w.mine, m.side,
		case when w.mine or w.editor or m.side = 'author' then m.writer end,
		m.role_name,
		case when m.side = 'reviewer' then l.label_set end,
		case when m.side = 'reviewer' then l.item end,
		case when m.withdrawn_at is null or w.mine or w.editor then m.body else '' end,
		m.created_at, m.edited_at, m.withdrawn_at is not null,
		w.mine and m.withdrawn_at is null and m.created_at > now() - interval '15 minutes' and public._conversation_open(c.id)
	from public.paper_messages m
	join public.paper_conversations c on c.id = m.conversation
	left join public.reviewer_labels l on l.id = c.label
	cross join lateral (
		select coalesce(m.writer = (select auth.uid()), false) as mine,
			public._side_in(c.id, (select auth.uid())) = 'editor' as editor
	) w
	where c.id = _conversation and public._in_conversation(c.id, (select auth.uid()))
	order by m.created_at, m.id;
$$;

create or replace function public.post_message (_conversation uuid, _body text) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_c public.paper_conversations := public._write_in(_conversation);
	_me uuid := (select auth.uid());
	_side public.paper_message_side := public._side_in(_conversation, _me);
	_id uuid;
begin
	insert into public.paper_messages (conversation, writer, side, role_name, body)
	values (
		_conversation, _me,
		_side,
		case _side when 'reviewer' then coalesce((select r.name from public.roles r where r.id = _c.role), _c.role_name) when 'editor' then coalesce((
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
			or (t.kind = 'editors' and exists (select from public.roles target where target.approver = held.id)))
	), told as (
		select t.reviewer as scholar from this t
		union select t.inviter from this t
		union select m.writer from public.paper_messages m where m.conversation = _conversation
		union select s.scholar from seats s where (select t.inviter from this t) is null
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
		returning conversation, writer, created_at, withdrawn_at
	), waiting as (
		select w.conversation, p.scholar, max(w.created_at) as latest
		from due w
		cross join lateral public._told_about(w.conversation) p
		left join public.paper_message_reads r on r.conversation = w.conversation and r.scholar = p.scholar
		where w.withdrawn_at is null and p.scholar is distinct from w.writer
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

-- Papers already submitted here have one too.
insert into public.paper_conversations (submission, kind)
select id, 'authors' from public.submissions where hosted;

-- Unread messages count after a decision too, and for authors.
create or replace function public.papers_needing_attention (_venue uuid default null) returns table (
	submission uuid,
	title text,
	venue uuid,
	need text,
	role uuid,
	role_name text,
	count integer
) language sql security definer stable
set
	search_path='' as $$
	with papers as (
		select s.id, s.title, s.venue, s.stage, s.created_at
		from public.submissions s
		where s.hosted and s.status = 'reviewing' and s.stage in ('submitted', 'returned', 'checked')
			and (s.venue = _venue or (_venue is null and exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			)))
	), handled as (
		select p.*, r.id as role, r.name as role_name, r.people_needed, r.priority
		from papers p
		join public.roles r on r.venueid = p.venue and r.priority > 0
		where p.stage = 'checked'
			and public.can_approve_assignment(p.id, r.id)
			and (_venue is not null or exists (
				select from public.assignments a
				join public.roles held on held.id = a.role
				where a.submission = p.id and a.scholar = (select auth.uid()) and a.approved
					and (held.priority = 0 or held.id = r.approver)
			))
	), needs as (
		select p.id, p.title, p.venue, p.created_at,
			case p.stage when 'submitted' then 'check' else 'returned' end as need,
			null::uuid as role, null::text as role_name, 0 as priority, 1 as count
		from papers p
		where p.stage in ('submitted', 'returned') and public._edits_submission(p.id)
			and (_venue is not null or (p.stage = 'submitted' and exists (
				select from public.assignments a
				join public.roles held on held.id = a.role
				where a.submission = p.id and a.scholar = (select auth.uid()) and a.approved and held.priority = 0
			)))
		union all
		-- Not only of papers under review, and for their authors too: a question can come after a decision.
		select s.id, s.title, s.venue, s.created_at, 'unread', null, null, 0, sum(u.count)::integer
		from public.paper_conversations c
		join public.submissions s on s.id = c.submission and s.hosted
		cross join lateral (select public._unread_messages(c.id, (select auth.uid())) as count) u
		where u.count > 0
			and (s.venue = _venue or (_venue is null and ((select auth.uid()) = any (s.authors) or exists (
				select from public.assignments a
				where a.submission = s.id and a.scholar = (select auth.uid()) and a.approved
			))))
			and public._in_conversation(c.id, (select auth.uid())) and public._conversation_open(c.id)
		group by s.id
		union all
		select h.id, h.title, h.venue, h.created_at, 'to_answer', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is not null and public._awaits_answer(a.id)
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'more_time', h.role, h.role_name, h.priority, (
			select count(*) from public.extension_requests e
			join public.assignments a on a.id = e.assignment
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed and e.status = 'open'
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'unanswered', h.role, h.role_name, h.priority, (
			select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited' and i.reply_by < now()
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'past_due', h.role, h.role_name, h.priority, (
			select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved and not a.completed
				and a.compensation_requested_at is null and a.due_at < now()
		)::integer
		from handled h
		union all
		select h.id, h.title, h.venue, h.created_at, 'too_few', h.role, h.role_name, h.priority, h.people_needed - (
			(select count(*) from public.assignments a
			where a.submission = h.id and a.role = h.role and a.approved)
			+ (select count(*) from public.review_invitations i
			where i.submission = h.id and i.role = h.role and i.status = 'invited')
		)::integer
		from handled h
		-- Nobody can be invited until its authors pay, which the payment column says.
		where not public._awaiting_payment(h.id)
	)
	select n.id, n.title, n.venue, n.need, n.role, n.role_name, n.count
	from needs n
	where n.count > 0
	order by n.created_at, n.id, n.priority,
		array_position(array['check', 'returned', 'unread', 'to_answer', 'more_time', 'unanswered', 'past_due', 'too_few'], n.need);
$$;

-- Two new emails that venues can word.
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
	('DueDateChanged', 'DueDateChanged'),
	('ExtensionDeclined', 'ExtensionDeclined'),
	('ExtensionRequested', 'ExtensionRequested'),
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteDeclined'),
	('MessageAmongEditors', 'MessageAmongEditors'),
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

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageFromAuthors', 'MessageFromReviewer', 'MessageToAuthors', 'MessageToReviewer', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');
