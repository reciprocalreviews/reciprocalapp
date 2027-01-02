-- Conversations about a paper reviewed here (#59, #297).
-- Each has a fixed audience, and public._in_conversation is the only rule for who is in it: reading,
-- writing, counting what is unread and emailing all ask it. An audience is never widened, because
-- people wrote for the one they were shown.
--
-- No client can read these tables: their rows show who is talking to whom. For the same reason they
-- are deliberately NOT audited (audit_log.sql), which would also copy what was said for good, and NOT
-- published to supabase_realtime.
create type public.paper_conversation_kind as enum(
	-- The paper's editors
	'editors',
	-- Its authors, and its editors who may know who they are
	'authors',
	-- Among the reviewers who have submitted, and the editors. It exists once it has opened.
	'reviewers',
	-- Whoever assigns one reviewer's role, and that reviewer
	'private'
);

alter type public.paper_conversation_kind OWNER to "postgres";

create type public.paper_message_side as enum('editor', 'reviewer', 'author');

alter type public.paper_message_side OWNER to "postgres";

create table if not exists public.paper_conversations (
	id uuid default gen_random_uuid() not null primary key,
	submission uuid not null references public.submissions (id) on delete cascade,
	kind public.paper_conversation_kind not null,
	-- The reviewer in a private one, until their account is erased, and the role they review in
	reviewer uuid default null references public.scholars (id) on delete set null,
	role uuid default null references public.roles (id) on delete set null,
	role_name text default null,
	-- What the reviewer is called where they aren't named, which outlasts their account
	label uuid default null references public.reviewer_labels (id) on delete set null,
	created_at timestamp with time zone not null default now()
);

create unique index paper_conversations_editors_index on public.paper_conversations using btree (submission)
where
	kind='editors';

create unique index paper_conversations_authors_index on public.paper_conversations using btree (submission)
where
	kind='authors';

create unique index paper_conversations_reviewers_index on public.paper_conversations using btree (submission)
where
	kind='reviewers';

create unique index paper_conversations_private_index on public.paper_conversations using btree (submission, role, reviewer);

create index paper_conversations_reviewer_index on public.paper_conversations using btree (reviewer);

create index paper_conversations_role_index on public.paper_conversations using btree (role);

create index paper_conversations_label_index on public.paper_conversations using btree (label);

create table if not exists public.paper_messages (
	id uuid default gen_random_uuid() not null primary key,
	conversation uuid not null references public.paper_conversations (id) on delete cascade,
	-- Null once the account is erased
	writer uuid default null references public.scholars (id) on delete set null,
	-- How they took part when they wrote it, and the name of their role, null for an author or a
	-- venue's admin
	side public.paper_message_side not null,
	role_name text default null,
	-- Markdown
	body text not null constraint paper_messages_body_check check (char_length(btrim(body)) between 1 and 20000),
	created_at timestamp with time zone not null default clock_timestamp(),
	edited_at timestamp with time zone default null,
	-- Its writer and the paper's editors can still read a withdrawn message
	withdrawn_at timestamp with time zone default null,
	-- Among reviewers: the writer's label, which outlives their account, and whether the others were
	-- shown their name when they wrote it. A venue can show less of it later, and never more.
	label uuid default null references public.reviewer_labels (id) on delete set null,
	named boolean not null default false,
	-- When an editor hid it from the other reviewers, such as for saying who wrote it
	hidden_at timestamp with time zone default null,
	-- Whether private.tell_conversations has considered who to email about it
	told boolean not null default false
);

create index paper_messages_conversation_index on public.paper_messages using btree (conversation, created_at);

create index paper_messages_writer_index on public.paper_messages using btree (writer);

create index paper_messages_label_index on public.paper_messages using btree (label);

create index paper_messages_untold_index on public.paper_messages using btree (created_at)
where
	not told;

-- What each person has read, which nobody else is ever told.
create table if not exists public.paper_message_reads (
	conversation uuid not null references public.paper_conversations (id) on delete cascade,
	scholar uuid not null references public.scholars (id) on delete cascade,
	-- When the latest message they have read was written
	read_to timestamp with time zone default null,
	-- When the latest message they were emailed about was written
	told_to timestamp with time zone default null,
	primary key (conversation, scholar)
);

create index paper_message_reads_scholar_index on public.paper_message_reads using btree (scholar);

--------------------------------------
-- Security
alter table public.paper_conversations OWNER to postgres;

alter table public.paper_conversations ENABLE row LEVEL SECURITY;

revoke all on table public.paper_conversations
from
	anon,
	authenticated,
	service_role;

alter table public.paper_messages OWNER to postgres;

alter table public.paper_messages ENABLE row LEVEL SECURITY;

revoke all on table public.paper_messages
from
	anon,
	authenticated,
	service_role;

alter table public.paper_message_reads OWNER to postgres;

alter table public.paper_message_reads ENABLE row LEVEL SECURITY;

revoke all on table public.paper_message_reads
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Who is in a conversation
-- Whether someone edits a paper: a venue admin, its seated editor, or whoever holds a role on it that
-- assigns the one given, or any role when none is. can_approve_assignment (assignments.sql) asks the
-- same of the caller; this answers about anyone, which is itself private.
create or replace function public._handles_paper (_submission uuid, _scholar uuid, _role uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select _scholar is not null and not public._is_recused(_submission, _scholar) and (
		exists (
			select from public.submissions s
			join public.venues v on v.id = s.venue
			where s.id = _submission and _scholar = any (v.admins)
		) or exists (
			select from public.assignments a
			join public.roles held on held.id = a.role
			where a.submission = _submission and a.scholar = _scholar and a.approved
				and (held.priority = 0 or exists (
					select from public.roles target
					where target.approver = held.id and (_role is null or target.id = _role)
				))
		)
	);
$$;

alter function public._handles_paper (uuid, uuid, uuid) OWNER to "postgres";

revoke
execute on function public._handles_paper (uuid, uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Whether someone is the reviewer in a private conversation, and still may be. Someone whose review was
-- withheld without pay is no longer assigned, but can still write to the editors about it.
create or replace function public._reviewer_in (_conversation uuid, _scholar uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.assignments a on a.submission = c.submission and a.role = c.role and a.scholar = c.reviewer
		where c.id = _conversation and c.kind = 'private' and c.reviewer = _scholar
			and not public._is_recused(c.submission, _scholar)
			and ((a.approved and a.confirmed_at is not null) or exists (
				select from public.reviews r
				cross join lateral public._review_decision(r.id) d
				where r.submission = c.submission and r.role = c.role and r.scholar = _scholar and d.outcome = 'withheld'
			))
	);
$$;

alter function public._reviewer_in (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._reviewer_in (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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

-- How someone takes part in a conversation, or null if they aren't in it. An author of a paper is only
-- ever that, whatever else they are.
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

alter function public._in_conversation (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._in_conversation (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Whether a conversation takes new messages. The authors' does unless they withdraw the paper, because
-- they can have a question after a decision or once it is done. Any other does until the paper leaves
-- review: the reviewers' only until a decision, unless the venue keeps it open, and a private one once
-- the reviewer has confirmed that they have no conflict and for as long as they are on the paper.
create or replace function public._conversation_open (_conversation uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission
		join public.venues v on v.id = s.venue
		where c.id = _conversation and s.hosted and s.stage <> 'withdrawn'
			and (c.kind = 'authors' or (s.status = 'reviewing' and s.stage <> 'rejected' and case c.kind
				when 'editors' then true
				when 'reviewers' then s.stage <> 'decided' or v.discuss_after_decision
				else public._reviewer_in(c.id, c.reviewer)
			end))
	);
$$;

alter function public._conversation_open (uuid) OWNER to "postgres";

revoke
execute on function public._conversation_open (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Starting
-- Every paper reviewed here has a conversation among its editors.
create or replace function public.start_editors_conversation () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	insert into public.paper_conversations (submission, kind) values (new.id, 'editors'), (new.id, 'authors')
	on conflict do nothing;
	return null;
end;
$$;

alter function public.start_editors_conversation () OWNER to "postgres";

revoke
execute on function public.start_editors_conversation ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger start_editors_conversation
after insert on public.submissions for each row when (new.hosted)
execute function public.start_editors_conversation ();

-- And one with each person whose role assigns nobody. Someone who assigns others is one of its editors.
create or replace function public.start_private_conversation () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	insert into public.paper_conversations (submission, kind, reviewer, role, role_name, label)
	select new.submission, 'private', new.scholar, new.role, r.name,
		case when public._review_form(new.submission, new.role) <> '[]'::jsonb
			then public._label_reviewer(new.submission, new.scholar) end
	from public.submissions s
	join public.roles r on r.id = new.role
	where s.id = new.submission and s.hosted and r.priority > 0
		and not exists (select from public.roles target where target.approver = r.id)
	on conflict do nothing;
	return null;
end;
$$;

alter function public.start_private_conversation () OWNER to "postgres";

revoke
execute on function public.start_private_conversation ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger start_private_conversation
after insert or update of approved on public.assignments for each row when (new.approved)
execute function public.start_private_conversation ();

--------------------------------------
-- Reading
-- How many messages someone else wrote there since the caller last read it.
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

alter function public._unread_messages (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._unread_messages (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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

-- Remember that the caller has read a conversation as far as a message. Someone who isn't in it is
-- told nothing.
create or replace function public.mark_read (_message uuid) returns void language sql security definer
set
	search_path='' as $$
	insert into public.paper_message_reads (conversation, scholar, read_to)
	select m.conversation, (select auth.uid()), m.created_at
	from public.paper_messages m
	where m.id = _message and public._in_conversation(m.conversation, (select auth.uid()))
	on conflict (conversation, scholar) do update
	set read_to = greatest(paper_message_reads.read_to, excluded.read_to);
$$;

alter function public.mark_read (uuid) OWNER to "postgres";

revoke
execute on function public.mark_read (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.mark_read (uuid) to authenticated;

--------------------------------------
-- Writing
-- Lock a conversation the caller may write in. One that isn't theirs is refused as one that doesn't
-- exist is.
create or replace function public._write_in (_conversation uuid) returns public.paper_conversations language plpgsql security definer
set
	search_path='' as $$
declare
	_c public.paper_conversations;
begin
	select * into _c from public.paper_conversations where id = _conversation for update;
	if not found or not public._in_conversation(_conversation, (select auth.uid())) then
		raise exception 'There is no such conversation' using errcode = 'RR096';
	end if;
	if not public._conversation_open(_conversation) then
		raise exception 'This conversation is closed' using errcode = 'RR097';
	end if;
	return _c;
end;
$$;

alter function public._write_in (uuid) OWNER to "postgres";

revoke
execute on function public._write_in (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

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

alter function public.post_message (uuid, text) OWNER to "postgres";

revoke
execute on function public.post_message (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.post_message (uuid, text) to authenticated;

-- Change what a message says, within 15 minutes of writing it.
create or replace function public.edit_message (_message uuid, _body text) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_m public.paper_messages;
begin
	select * into _m from public.paper_messages where id = _message and writer = (select auth.uid()) for update;
	if not found then
		raise exception 'There is no such message' using errcode = 'RR096';
	end if;
	perform public._write_in(_m.conversation);
	if _m.withdrawn_at is not null or _m.created_at <= now() - interval '15 minutes' then
		raise exception 'It is too late to edit this message' using errcode = 'RR098';
	end if;
	update public.paper_messages set body = _body, edited_at = now() where id = _message and body <> _body;
end;
$$;

alter function public.edit_message (uuid, text) OWNER to "postgres";

revoke
execute on function public.edit_message (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.edit_message (uuid, text) to authenticated;

-- Take back a message, at any time, for as long as they are in the conversation.
create or replace function public.withdraw_message (_message uuid) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	update public.paper_messages set withdrawn_at = coalesce(withdrawn_at, now())
	where id = _message and writer = (select auth.uid()) and public._in_conversation(conversation, (select auth.uid()));
	if not found then
		raise exception 'There is no such message' using errcode = 'RR096';
	end if;
end;
$$;

alter function public.withdraw_message (uuid) OWNER to "postgres";

revoke
execute on function public.withdraw_message (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.withdraw_message (uuid) to authenticated;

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

--------------------------------------
-- Telling
-- Who is emailed about a conversation. A venue's admins can read it, but hear about it only when the
-- paper has no editor, or once they have written in it. A reviewer's messages go to whoever invited
-- them, or the paper's editor.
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

alter function public._told_about (uuid) OWNER to "postgres";

revoke
execute on function public._told_about (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Email people about messages they haven't read: once, until they have read them. It waits five
-- minutes, so that nobody is emailed about what they are reading, or what was withdrawn at once.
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

alter function private.tell_conversations () OWNER to "postgres";

revoke
execute on function private.tell_conversations ()
from
	public,
	anon,
	authenticated,
	service_role;
