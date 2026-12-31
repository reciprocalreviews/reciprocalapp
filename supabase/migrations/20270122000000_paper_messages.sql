-- Conversations about a paper reviewed here: among its editors, and between them and each reviewer (#297).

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
	-- Whoever assigns one reviewer's role, and that reviewer
	'private'
);

alter type public.paper_conversation_kind OWNER to "postgres";

create type public.paper_message_side as enum('editor', 'reviewer');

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

create unique index paper_conversations_private_index on public.paper_conversations using btree (submission, role, reviewer);

create index paper_conversations_reviewer_index on public.paper_conversations using btree (reviewer);

create index paper_conversations_role_index on public.paper_conversations using btree (role);

create index paper_conversations_label_index on public.paper_conversations using btree (label);

create table if not exists public.paper_messages (
	id uuid default gen_random_uuid() not null primary key,
	conversation uuid not null references public.paper_conversations (id) on delete cascade,
	-- Null once the account is erased
	writer uuid default null references public.scholars (id) on delete set null,
	-- How they took part when they wrote it, and the name of their role, null for a venue's admin
	side public.paper_message_side not null,
	role_name text default null,
	-- Markdown
	body text not null constraint paper_messages_body_check check (char_length(btrim(body)) between 1 and 20000),
	created_at timestamp with time zone not null default clock_timestamp(),
	edited_at timestamp with time zone default null,
	-- Its writer and the paper's editors can still read a withdrawn message
	withdrawn_at timestamp with time zone default null,
	-- Whether private.tell_conversations has considered who to email about it
	told boolean not null default false
);

create index paper_messages_conversation_index on public.paper_messages using btree (conversation, created_at);

create index paper_messages_writer_index on public.paper_messages using btree (writer);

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

create or replace function public._in_conversation (_conversation uuid, _scholar uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission and s.hosted
		where c.id = _conversation
			and (public._handles_paper(c.submission, _scholar, c.role) or public._reviewer_in(c.id, _scholar))
	);
$$;

alter function public._in_conversation (uuid, uuid) OWNER to "postgres";

revoke
execute on function public._in_conversation (uuid, uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Whether a conversation takes new messages: until its paper leaves review, and in a private one, once
-- the reviewer has confirmed that they have no conflict and for as long as they are on the paper.
create or replace function public._conversation_open (_conversation uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select exists (
		select from public.paper_conversations c
		join public.submissions s on s.id = c.submission
		where c.id = _conversation and s.hosted and s.status = 'reviewing' and s.stage not in ('withdrawn', 'rejected')
			and (c.kind = 'editors' or public._reviewer_in(c.id, c.reviewer))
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
	insert into public.paper_conversations (submission, kind) values (new.id, 'editors')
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
-- while someone can write in it. The reviewer is named to editors and to themselves.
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
		(case when public._reviewer_in(c.id, (select auth.uid())) then 'reviewer' else 'editor' end)::public.paper_message_side,
		c.reviewer, coalesce(r.name, c.role_name), l.label_set, l.item, o.open, m.count, public._unread_messages(c.id, (select auth.uid())), m.latest
	from public.paper_conversations c
	left join public.roles r on r.id = c.role
	left join public.reviewer_labels l on l.id = c.label
	cross join lateral (select public._conversation_open(c.id) as open) o
	cross join lateral (
		select count(*)::integer as count, max(p.created_at) as latest from public.paper_messages p where p.conversation = c.id
	) m
	where c.submission = _submission and public._in_conversation(c.id, (select auth.uid()))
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

-- What was said in a conversation, oldest first. Editors are known to a reviewer only by their role.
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
		case when w.mine or w.editor then m.writer end,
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
			public._handles_paper(c.submission, (select auth.uid()), c.role)
				and not public._reviewer_in(c.id, (select auth.uid())) as editor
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
	_reviewing boolean := public._reviewer_in(_conversation, _me);
	_id uuid;
begin
	insert into public.paper_messages (conversation, writer, side, role_name, body)
	values (
		_conversation, _me,
		(case when _reviewing then 'reviewer' else 'editor' end)::public.paper_message_side,
		case when _reviewing then coalesce((select r.name from public.roles r where r.id = _c.role), _c.role_name) else (
			-- The most senior role they hold on the paper that makes them one of its editors
			select held.name from public.assignments a
			join public.roles held on held.id = a.role
			where a.submission = _c.submission and a.scholar = _me and a.approved
				and (held.priority = 0 or exists (select from public.roles target where target.approver = held.id))
			order by held.priority limit 1
		) end,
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
			or (t.kind = 'editors' and exists (select from public.roles target where target.approver = held.id)))
	), told as (
		select t.reviewer as scholar from this t
		union select t.inviter from this t
		union select m.writer from public.paper_messages m where m.conversation = _conversation
		union select s.scholar from seats s where (select t.inviter from this t) is null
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

-- Papers already under review here have them too.
insert into public.paper_conversations (submission, kind)
select id, 'editors' from public.submissions where hosted;

insert into public.paper_conversations (submission, kind, reviewer, role, role_name, label)
select distinct on (a.submission, a.role, a.scholar) a.submission, 'private'::public.paper_conversation_kind, a.scholar, a.role, r.name, l.id
from public.assignments a
join public.submissions s on s.id = a.submission and s.hosted
join public.roles r on r.id = a.role and r.priority > 0
left join public.reviewer_labels l on l.submission = a.submission and l.scholar = a.scholar
where a.approved and not exists (select from public.roles target where target.approver = r.id);

-- Counts the messages an editor hasn't read.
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
		select p.id, p.title, p.venue, p.created_at, 'unread', null, null, 0, (
			select sum(public._unread_messages(c.id, (select auth.uid()))) from public.paper_conversations c
			where c.submission = p.id and public._in_conversation(c.id, (select auth.uid()))
		)::integer
		from papers p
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

-- Messages are part of what is erased and exported.
create or replace function public.forget_scholar (_scholar uuid) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_placeholder text := 'erased-' || _scholar || '@invalid';
	_emails int;
	_copied int;
	_audit int;
	_old_email text;
	-- How many ORCID mirror rows went with them. Always 0 or 1; reported because the
	-- receipt is what an erasure request is answered with.
	_orcid integer := 0;
begin
	if _scholar is null then
		raise exception 'forget_scholar requires a scholar id';
	end if;

	-- Captured BEFORE the scholars row below is scrubbed. Mail where this scholar was
	-- merely copied, or was the person replies went to, is reachable only by address:
	-- emails.cc and emails.reply_to hold addresses, and neither is matched by the
	-- scholar/sender scrub further down.
	select email into _old_email from public.scholars where id = _scholar;

	-- The identity behind the account. The row stays so the foreign keys hold, but
	-- nothing in it points at a person any more, and the credentials are destroyed
	-- so the account cannot be used again.
	update auth.users
	set
		email = _placeholder,
		phone = null,
		encrypted_password = null,
		raw_user_meta_data = '{}'::jsonb,
		raw_app_meta_data = '{}'::jsonb,
		confirmation_token = '',
		recovery_token = '',
		email_change = ''
	where id = _scholar;

	-- ORCID is the login identity; `status` is free text the scholar wrote about
	-- themselves and can name anyone.
	update public.scholars
	set
		name = null,
		email = null,
		orcid = null,
		-- Erasure destroys the identity, so it must destroy the privilege with it. A
		-- tombstone that is still a steward appears on the public /about list as
		-- "anonymous", still satisfies isSteward(), and would satisfy set_steward's
		-- last-steward guard on behalf of a uuid nobody can sign into — letting the
		-- last real steward be demoted while nobody is left who can act.
		steward = false,
		-- Emptied rather than nulled: `status` is NOT NULL. It is free text the
		-- scholar wrote about themselves and can name anyone, so it has to go.
		status = '',
		-- The same holds for what they said they can evaluate.
		topics = '',
		methods = '',
		available = false
	where id = _scholar;

	-- What they wrote when offering to review: free text, like the status, about a paper.
	-- The offers themselves stay, as the rest of their assignments do.
	delete from public.offer_expertise e using public.assignments a
	where e.assignment = a.id and a.scholar = _scholar;

	-- Papers they had begun and not submitted. Nobody else has ever seen them.
	delete from public.submission_drafts where creator = _scholar;

	-- Files on submitted papers stay for their other authors, but not who sent them or what they
	-- called them, which is often their name. Nor what they opened.
	update public.submission_files set uploader = null, original_name = '' where uploader = _scholar;
	update public.file_downloads set scholar = null where scholar = _scholar;

	-- Invitations to link this account, or sent to their address. The messages are attributed to
	-- nobody and hold a working link, so the pass over emails below would miss them.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb,
		wording = null
	where event in (
		'AuthorInvited', 'SubmissionWithdrawn', 'AuthorRemoved',
		'ReviewInvitedByEmail', 'ReviewReminderByEmail', 'ReviewInvitationCancelled'
	) and scholar is null and (
		lower(email) = lower(_old_email)
		or id in (
			select i.email_id from public.author_invitations i
			join public.submission_people p on p.id = i.person
			where p.scholar = _scholar
		)
		or id in (
			select l.email_id from public.review_invitation_links l
			join public.review_invitations i on i.id = l.invitation
			where i.scholar = _scholar
		)
	);
	delete from public.author_invitations i using public.submission_people p
	where p.id = i.person and (p.scholar = _scholar or lower(p.email) = lower(_old_email));

	-- Letters they wrote as an editor are the venue's word to its authors, so they stay, unsigned.
	update public.submission_letters set writer = null where writer = _scholar;
	update public.submission_checks set checker = null where checker = _scholar;

	-- Invitations to review: what they wrote goes, and one still waiting for an answer won't get it.
	-- Not cancelled through _cancel_invitations, which would write to them. Those sent to their
	-- address keep nothing of whom they were to.
	delete from public.review_invitation_links l using public.review_invitations i
	where i.id = l.invitation and (i.scholar = _scholar or i.email = lower(_old_email));
	update public.review_invitations
	set note = '', name = '', email = null, reminder = null, reminder_writer = null,
		status = case when status = 'invited' then 'cancelled' else status end
	where scholar = _scholar or email = lower(_old_email);
	update public.review_invitations set inviter = null where inviter = _scholar;
	update public.review_invitations set reminder_writer = null where reminder_writer = _scholar;
	delete from public.email_authors where scholar = _scholar;

	-- A review they never submitted, which nobody else has read, goes. One they did is part of how the
	-- paper was decided, so it stays without their name, and without what they changed since.
	delete from public.reviews r
	where r.scholar = _scholar and not exists (select from public.review_versions v where v.review = r.id);
	update public.reviews set scholar = null, draft = '{}'::jsonb where scholar = _scholar;
	-- Other reviewers still know them by the label.
	update public.reviewer_labels set scholar = null where scholar = _scholar;
	-- What they decided about others' reviews stays, unsigned, as their letters do.
	update public.review_decisions set decider = null where decider = _scholar;

	-- What they wrote in conversations about papers stays, unsigned, and what they had read goes.
	update public.paper_messages set writer = null where writer = _scholar;
	update public.paper_conversations set reviewer = null where reviewer = _scholar;
	delete from public.paper_message_reads where scholar = _scholar;

	-- What editors wrote to remind them, and that they wrote to remind others.
	update public.review_reminders set writer = null where writer = _scholar;
	update public.review_reminders m set message = null, writer = null from public.assignments a
	where a.id = m.assignment and a.scholar = _scholar and m.message is not null;

	-- Why they asked for more time.
	update public.extension_requests e set reason = '' from public.assignments a
	where a.id = e.assignment and a.scholar = _scholar;

	-- Requests to change a paper's authors keep the list before and after: their entry in each goes,
	-- and so does the reason they wrote for any of their own.
	update public.author_change_requests r
	set
		previous = public._without_contact(r.previous, _scholar, _old_email),
		people = public._without_contact(r.people, _scholar, _old_email),
		reason = case when r.proposer = _scholar then '' else r.reason end
	where r.proposer = _scholar
		or r.previous <> public._without_contact(r.previous, _scholar, _old_email)
		or r.people <> public._without_contact(r.people, _scholar, _old_email);

	-- Where someone listed them as an author by address, before or without an account. The entry
	-- stays, blank, so that the other authors keep their order.
	if _old_email is not null then
		update public.submission_people
		set name = '', email = null, affiliation = ''
		where lower(email) = lower(_old_email);

		update public.submission_drafts d
		set people = (
			select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb)
			from jsonb_array_elements(d.people) with ordinality as p
			where lower(coalesce(p.value ->> 'email', '')) <> lower(_old_email)
		)
		where position(lower(_old_email) in lower(d.people::text)) > 0;
	end if;

	-- The verification email itself. It is attributed to NOBODY — null scholar, null sender,
	-- so that no branch of the emails SELECT policy matches it and the requester cannot read
	-- the token back out of `args` — which means the redaction pass below, keyed on exactly
	-- those two columns, has never touched it. An erased scholar's unverified candidate
	-- address therefore survived in `email`, and the raw verification URL in `args`,
	-- indefinitely. email_verifications.email_id is what makes it findable (#27).
	--
	-- Runs BEFORE the delete below, because it reads the row being deleted.
	update public.emails
	set
		email = _placeholder,
		args = '[]'::jsonb
	where
		id in (
			select email_id from public.email_verifications
			where scholar = _scholar and email_id is not null
		);

	-- A pending verification holds an address that was never even confirmed.
	delete from public.email_verifications where scholar = _scholar;

	-- The ORCID mirror: a cached copy of their name's worth of public record --
	-- affiliation, keywords, recent publications. A hard DELETE rather than a scrub,
	-- and the one table here that gets one, because it is DERIVED: nothing references
	-- it and it can be rebuilt by re-fetching, so there is no reason to keep a husk.
	--
	-- The foreign key is ON DELETE CASCADE and that is NOT enough on its own. Erasure
	-- anonymises the scholar row in place rather than deleting it, so no cascade ever
	-- fires -- the same reason email_verifications is deleted by hand above.
	--
	-- The scholars UPDATE below nulls `orcid`, which is what stops the row coming back:
	-- claim_orcid_refresh skips a scholar with no iD, and the edge function re-reads the
	-- iD before writing, so a batch claimed moments before this runs writes nothing.
	with dropped as (
		delete from public.orcid_profiles where scholar = _scholar returning 1
	) select count(*) into _orcid from dropped;

	-- Queued and sent mail carries the address and, in `args`, rendered values that
	-- can include their name. The row stays as evidence that a message was sent;
	-- its contents do not.
	update public.emails
	set
		email = _placeholder,
		subject = null,
		message = null,
		args = '[]'::jsonb,
		wording = null,
		-- Mail addressed TO this scholar may also have copied others and named a third
		-- party as its reply address. Neither belongs to the erased scholar, but both are
		-- contents of a message whose contents are being destroyed.
		cc = null,
		reply_to = null
	where scholar = _scholar or sender = _scholar;
	get diagnostics _emails = row_count;

	-- Mail about SOMEBODY ELSE that merely copied this scholar, or that replied to them.
	-- The rest of the row belongs to other people and stays; only this scholar's address
	-- leaves it. Without this pass an erased address survived indefinitely in notices about
	-- other scholars — the exact thing erasure exists to prevent.
	if _old_email is not null then
		update public.emails
		set
			cc = nullif(array_remove(cc, _old_email), '{}'::text[]),
			-- One address, or several joined by commas (venue_reply_to): the others stay.
			reply_to = nullif(array_to_string(array(
				select u.address
				from unnest(string_to_array(reply_to, ', ')) with ordinality as u (address, position)
				where lower(u.address) <> lower(_old_email)
				order by u.position
			), ', '), '')
		where (cc is not null and _old_email = any (cc))
			or lower(_old_email) = any (string_to_array(lower(reply_to), ', '));
		get diagnostics _copied = row_count;

		-- A venue may have named their address as one of its own. With none left, its replies go
		-- back to its first admin.
		update public.venues
		set reply_emails = array(
			select u.address
			from unnest(reply_emails) with ordinality as u (address, position)
			where lower(u.address) <> lower(_old_email)
			order by u.position
		)
		where lower(_old_email) = any (string_to_array(lower(array_to_string(reply_emails, ',')), ','));
	else
		_copied := 0;
	end if;

	-- audit_log keeps WHOLE rows, so every edit this scholar's profile ever
	-- received contains their name and address. Scrub the payloads and the actor,
	-- leaving which table changed and when — the append-only guard permits exactly
	-- this much and nothing more.
	perform set_config('app.erasure', 'on', true);

	update public.audit_log
	set
		before = case when before is not null then '{}'::jsonb end,
		after = case when after is not null then '{}'::jsonb end
	where tbl = 'scholars' and row_id = _scholar;
	get diagnostics _audit = row_count;

	update public.audit_log set actor = null where actor = _scholar;

	-- token_events.actor is the only field here that names a person; the ownership
	-- columns are left untouched, because the ledger is reconstructed from them.
	update public.token_events set actor = null where actor = _scholar;

	perform set_config('app.erasure', '', true);

	insert into public.erasures (subject, completed_at)
	values (_scholar, now())
	on conflict (subject) do update set completed_at = now();

	return jsonb_build_object(
		'scholar', _scholar,
		'emails_scrubbed', _emails,
		-- Reported separately from emails_scrubbed: these rows were not scrubbed, only
		-- de-addressed, and the receipt should not imply that mail about other people was
		-- emptied out.
		'emails_uncopied', _copied,
		'audit_payloads_scrubbed', _audit,
		'orcid_profile_deleted', _orcid
	);
end;
$$;

create or replace function public.export_scholar_data (_scholar uuid default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_target uuid := coalesce(_scholar, _caller);
	_target_email text;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _target <> _caller and not public.isSteward() then
		raise exception 'You can only export your own data' using errcode = 'RR006';
	end if;

	-- Resolved once rather than per row: emails.cc holds addresses, not ids.
	select email into _target_email from public.scholars s where s.id = _target;

	return jsonb_build_object(
		'exported_at', now(),
		'scholar', (select to_jsonb(s) from public.scholars s where s.id = _target),
		'volunteering', (select coalesce(jsonb_agg(to_jsonb(v)), '[]'::jsonb) from public.volunteers v where v.scholarid = _target),
		'submissions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.submissions x where _target = any (x.authors)),
		-- Only their writer may read drafts, so an export a steward runs for someone gets null.
		'submission_drafts', case when _target = _caller then
			(select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) from public.submission_drafts d where d.creator = _target) end,
		'submission_files', (select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public.submission_files f
			where f.uploader = _target and (f.draft is null or _target = _caller)),
		'file_downloads', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.file_downloads l
			where l.scholar = _target),
		-- Their own entry on each paper, not their co-authors' addresses.
		'authorship', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.submission_people p
			where p.scholar = _target or lower(p.email) = lower(_target_email)),
		'submission_answers', (select coalesce(jsonb_agg(to_jsonb(w)), '[]'::jsonb)
			from public.submission_answers w join public.submissions x on x.id = w.submission where _target = any (x.authors)),
		-- Not the author lists, which hold their co-authors' addresses.
		'author_change_requests', (select coalesce(jsonb_agg(to_jsonb(q) - 'people' - 'previous' - 'decider'), '[]'::jsonb)
			from public.author_change_requests q where q.proposer = _target),
		'submission_letters', (select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb) from public.submission_letters l where l.writer = _target),
		-- Not who invited them, which the invitation didn't say.
		'review_invitations', (select coalesce(jsonb_agg(to_jsonb(i) - 'inviter' - 'reminder' - 'reminder_writer' - 'reminder_off'), '[]'::jsonb)
			from public.review_invitations i where i.scholar = _target or i.email = lower(_target_email)),
		'assignments', (select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb) from public.assignments a where a.scholar = _target),
		'review_decisions', (select coalesce(jsonb_agg(to_jsonb(d) - 'decider' order by d.id), '[]'::jsonb)
			from public.review_decisions d where d.decider = _target),
		-- Only their writer may read what they haven't submitted, as with drafts of papers.
		'reviews', (select coalesce(jsonb_agg(
				case when _target = _caller then to_jsonb(r) else to_jsonb(r) - 'draft' end || jsonb_build_object('submitted', (
					select coalesce(jsonb_agg(to_jsonb(v) || jsonb_build_object('answers', (
						select jsonb_agg(to_jsonb(w) - 'version' order by w.position) from public.review_answers w where w.version = v.id
					)) order by v.version), '[]'::jsonb)
					from public.review_versions v where v.review = r.id
				), 'decisions', (
					select coalesce(jsonb_agg(to_jsonb(d) - 'review' - 'decider' order by d.id), '[]'::jsonb)
					from public.review_decisions d where d.review = r.id
				))
			), '[]'::jsonb)
			from public.reviews r where r.scholar = _target
				and (_target = _caller or exists (select from public.review_versions v where v.review = r.id))),
		-- What other reviewers call them.
		'reviewer_labels', (select coalesce(jsonb_agg(to_jsonb(l) - 'id'), '[]'::jsonb)
			from public.reviewer_labels l where l.scholar = _target),
		-- Not what others wrote back, which names them.
		'paper_messages', (select coalesce(jsonb_agg(to_jsonb(m) - 'told' || jsonb_build_object('submission', c.submission) order by m.created_at), '[]'::jsonb)
			from public.paper_messages m join public.paper_conversations c on c.id = m.conversation where m.writer = _target),
		'extension_requests', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.extension_requests e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		-- What they said they could evaluate when offering, kept apart from the assignment.
		'offer_expertise', (select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb)
			from public.offer_expertise e join public.assignments a on a.id = e.assignment where a.scholar = _target),
		'conflicts', (select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) from public.conflicts c where c.scholarid = _target),
		'supported_proposals', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.supporters p where p.scholarid = _target),
		'thanks_written', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.thanks t where t.author = _target),
		'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.seq), '[]'::jsonb) from public.transactions t
			where t.creator = _target or t.from_scholar = _target or t.to_scholar = _target),
		'tokens_held', (select coalesce(jsonb_object_agg(currency, n), '{}'::jsonb)
			from (select currency, count(*) as n from public.tokens where scholar = _target group by currency) c),
		-- The ledger makes this possible for the first time: before token_events
		-- there was no record of where a scholar's tokens had been.
		'token_history', (select coalesce(jsonb_agg(to_jsonb(e) order by e.seq), '[]'::jsonb)
			from public.token_events e where e.scholar = _target or e.prev_scholar = _target),
		-- Addressed to them, or copied on it. `m.scholar` names only the To recipient, so
		-- before the cc branch a scholar's own export said nothing about notices they
		-- actually received. SECURITY DEFINER, so this scan is not limited by the emails
		-- SELECT policy — which is what lets it report mail the scholar received but cannot
		-- read the row for. Still only the event and the time: the export says what
		-- arrived, not what it said.
		'emails_received', (select coalesce(jsonb_agg(jsonb_build_object('event', m.event, 'time_sent', m.time_sent)), '[]'::jsonb)
			from public.emails m
			where m.scholar = _target
				or (_target_email is not null and m.cc is not null and _target_email = any (m.cc))),
		-- Which notices they have silenced. Small, but it is a preference they set, and so
		-- part of what the platform holds about them.
		'notification_settings', (select coalesce(jsonb_agg(to_jsonb(n)), '[]'::jsonb)
			from public.notification_settings n where n.scholar = _target),
		-- The ORCID mirror. Arguably redundant -- it is a copy of their own public ORCID
		-- record, which they can get from ORCID -- but the promise is everything the
		-- platform holds about them, the platform holds this, and an export that quietly
		-- omitted a section their profile page displays would be a broken promise found
		-- by whoever compared the two.
		'orcid_profile', (select to_jsonb(p) from public.orcid_profiles p where p.scholar = _target)
	);
end;
$$;

-- Three new emails that venues can word, one of which can be turned off.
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
	('MessageFromReviewer', 'MessageFromReviewer'),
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

delete from public.email_templates where event not in ('AccessibleVersionAdded', 'AccessibleVersionRequested', 'AssignmentApproved', 'AssignmentClosedUnpaid', 'AssignmentRemoved', 'AuthorChangeApproved', 'AuthorChangeDeclined', 'AuthorChangeProposed', 'AuthorChangeRequested', 'AuthorDisowned', 'AuthorInvited', 'AuthorIsAssigned', 'AuthorLinked', 'AuthorListed', 'AuthorRemoved', 'CallForVolunteers', 'ClaimDeclined', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'DueDateChanged', 'ExtensionDeclined', 'ExtensionRequested', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'MessageFromReviewer', 'MessageToReviewer', 'NewFilesAllowed', 'NewFileVersion', 'NewOffer', 'NewVolunteer', 'OfferDeclined', 'PaperRejected', 'PaperRejectedByOther', 'PaperReturned', 'PaperSentBack', 'RefundNeedsApproval', 'RemovedFromPaper', 'ReviewDueSoon', 'ReviewerConflicted', 'ReviewInvitationAccepted', 'ReviewInvitationCancelled', 'ReviewInvitationDeclined', 'ReviewInvited', 'ReviewInvitedByEmail', 'ReviewOfferAccepted', 'ReviewOverdue', 'ReviewOverdueToEditors', 'ReviewReminder', 'ReviewReminderByEmail', 'ReviewReturned', 'ReviewRevised', 'ReviewSubmitted', 'ReviewWithheld', 'RoleDeleted', 'RoleEnrolled', 'RoleInvite', 'RolePriorityChanged', 'RoleRemoved', 'SubmissionAssignedEditor', 'SubmissionCharged', 'SubmissionChargeNudge', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionHandedOff', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionRefunded', 'SubmissionsAssigned', 'SubmissionsAssignedEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'SubmissionWithdrawn', 'ThanksDeclined', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionDeclinedVenue', 'UnmatchedNameJoined', 'VenueAddressChanged', 'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueOutOfTokens', 'VenueReactivated', 'VolunteerPaused', 'VolunteerResumed', 'WithdrawalClosed', 'WithdrawalToClose', 'WithdrawnAssignment', 'WorkCompensated');

insert into public.notification_preferences (key, default_on) values
	('AvailabilityReminder', true),
	('CallForVolunteers', true),
	('CompensationChanged', true),
	('CompensationRequested', true),
	('ConflictDeclared', false),
	('CurrencyDigest', true),
	('InviteAccepted', true),
	('MessageAmongEditors', true),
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
	('InviteAccepted', 'InviteAccepted'),
	('InviteDeclined', 'InviteAccepted'),
	('MessageAmongEditors', 'MessageAmongEditors'),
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

delete from public.optional_emails where event not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationPending', 'CompensationRequested', 'CompensationRequestedToAdmins', 'CompensationRequestedToEditors', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'InviteDeclined', 'MessageAmongEditors', 'NewOffer', 'NewVolunteer', 'ProposalDeclined', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionEditorConflicted', 'SubmissionIDChanged', 'SubmissionNeedsEditor', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VenueReactivated', 'VolunteerDigest', 'VolunteerPaused', 'VolunteerResumed');
delete from public.notification_preferences where key not in ('AvailabilityReminder', 'CallForVolunteers', 'CompensationChanged', 'CompensationRequested', 'ConflictDeclared', 'CurrencyDigest', 'InviteAccepted', 'MessageAmongEditors', 'NewOffer', 'NewVolunteer', 'ProposalSupported', 'SubmissionClaimed', 'SubmissionDone', 'SubmissionIDChanged', 'SubmissionsNeedEditors', 'SubmissionsReady', 'ThanksPendingReview', 'ThanksReceived', 'ThanksShared', 'TokensMinted', 'TokensReceived', 'TransactionApproved', 'TransactionsPending', 'UnmatchedNameJoined', 'VenueApproved', 'VenueDeactivated', 'VolunteerDigest', 'VolunteerPaused');

select
	cron.schedule (
		'tell-conversations',
		'* * * * *',
		$$select private.tell_conversations()$$
	);
