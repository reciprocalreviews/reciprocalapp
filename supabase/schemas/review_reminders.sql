-- Reminding reviewers when their reviews are due and late, and telling editors about late ones (#59,
-- #296). Nobody is ever taken off a paper for being late: that is for its editors to decide.
create type public.review_reminder_kind as enum('due_soon', 'overdue', 'editors');

alter type public.review_reminder_kind OWNER to "postgres";

-- What is still to be sent, and has been, about when someone's work on a paper is due. A row of each
-- kind is made whenever a due date is set, and changing the date starts them all again.
create table if not exists public.review_reminders (
	assignment uuid not null references public.assignments (id) on delete cascade,
	kind public.review_reminder_kind not null,
	-- When the due date was set, which a reminder can't go halfway to without
	since timestamp with time zone not null default now(),
	sent_at timestamp with time zone default null,
	-- Whether not to send it, and the subject and message to send instead of the venue's if someone
	-- wrote one, and who did. Never for the kind that goes to editors.
	off boolean not null default false,
	message jsonb default null,
	writer uuid default null references public.scholars (id) on delete set null,
	primary key (assignment, kind)
);

create index review_reminders_writer_index on public.review_reminders using btree (writer);

--------------------------------------
-- Security
alter table public.review_reminders OWNER to postgres;

alter table public.review_reminders ENABLE row LEVEL SECURITY;

-- Read and written only through the functions below.
revoke all on table public.review_reminders
from
	anon,
	authenticated,
	service_role;

--------------------------------------
-- Functions
-- start_review_reminders: line up the reminders for a new due date. What an editor wrote or turned off
-- is kept, except the wording of one that was already sent.
create or replace function public.start_review_reminders () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if tg_op = 'UPDATE' and old.approved and new.due_at is not distinct from old.due_at then
		return null;
	end if;
	insert into public.review_reminders (assignment, kind)
	select new.id, k
	from unnest(enum_range(null::public.review_reminder_kind)) k
	where exists (select from public.submissions s where s.id = new.submission and s.hosted)
		and exists (select from public.roles r where r.id = new.role and r.priority > 0)
	on conflict (assignment, kind) do update
	set since = now(), sent_at = null,
		message = case when review_reminders.sent_at is null then review_reminders.message end,
		writer = case when review_reminders.sent_at is null then review_reminders.writer end;
	return null;
end;
$$;

alter function public.start_review_reminders () OWNER to "postgres";

revoke
execute on function public.start_review_reminders ()
from
	public,
	anon,
	authenticated,
	service_role;

create trigger start_review_reminders
after insert or update of approved,
due_at on public.assignments for each row when (
	new.approved
	and new.due_at is not null
)
execute function public.start_review_reminders ();

-- _review_remind_at: when a reminder goes out: three days before the review is due, or halfway there
-- if they had less than six; and a day after, for the one to whoever is late and the one to editors.
create or replace function public._review_remind_at (
	_kind public.review_reminder_kind,
	_since timestamp with time zone,
	_due_at timestamp with time zone
) returns timestamp with time zone language sql stable
set
	search_path='' as $$
	select case _kind
		when 'due_soon' then _due_at - least(interval '3 days', (_due_at - _since) / 2)
		else _due_at + interval '1 day'
	end;
$$;

alter function public._review_remind_at (
	public.review_reminder_kind,
	timestamp with time zone,
	timestamp with time zone
) OWNER to "postgres";

revoke
execute on function public._review_remind_at (
	public.review_reminder_kind,
	timestamp with time zone,
	timestamp with time zone
)
from
	public,
	anon,
	authenticated,
	service_role;

-- _review_outstanding: whether someone has a review to submit here: one never submitted, or one sent
-- back to be improved. Roles without a review form are left alone, because we can't tell whether their
-- work is done.
create or replace function public._review_outstanding (_assignment uuid) returns boolean language sql security definer stable
set
	search_path='' as $$
	select public._reviewing_seat(_assignment) and exists (
		select from public.assignments a
		where a.id = _assignment and a.compensation_requested_at is null
			and not public._is_recused(a.submission, a.scholar)
			and (
				public._review_form(a.submission, a.role) <> '[]'::jsonb
				or exists (select from public.reviews r where r.assignment = a.id)
			)
	);
$$;

alter function public._review_outstanding (uuid) OWNER to "postgres";

revoke
execute on function public._review_outstanding (uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- Send what is due, once each, unless it was turned off. Nothing goes out while a request for more time
-- is waiting for an answer. Editors get one email for all the reviews of a paper that become late
-- together. Run hourly by the `remind-reviewers` cron job.
create or replace function private.remind_reviewers () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_r record;
	_event text;
	_late uuid[] := '{}';
begin
	for _r in
		select m.*
		from public.review_reminders m
		join public.assignments a on a.id = m.assignment
		where m.sent_at is null and not m.off
			and now() >= public._review_remind_at(m.kind, m.since, a.due_at)
			and (m.kind <> 'due_soon' or a.due_at > now())
			and (m.kind = 'editors' or exists (
				select from public.scholars s where s.id = a.scholar and s.email is not null
			))
			and not exists (
				select from public.extension_requests e where e.assignment = a.id and e.status = 'open'
			)
			and public._review_outstanding(a.id)
		order by a.due_at, m.assignment, m.kind
		for update of m skip locked
	loop
		if _r.kind = 'editors' then
			_late := _late || _r.assignment;
		else
			_event := case _r.kind when 'due_soon' then 'ReviewDueSoon' else 'ReviewOverdue' end;
			perform public._use_messages(jsonb_build_object(_event, _r.message), array[_event], _r.writer);
			perform public._tell_due_date(_r.assignment, _event);
		end if;
		update public.review_reminders set sent_at = now() where assignment = _r.assignment and kind = _r.kind;
	end loop;
	perform public._use_messages(null, '{}', null);
	perform public._tell_inviter(l.submission, l.role, l.inviter, 'ReviewOverdueToEditors')
	from (
		select distinct a.submission, a.role, (
			select i.inviter from public.review_invitations i
			where i.submission = a.submission and i.role = a.role and i.scholar = a.scholar and i.status = 'accepted'
			order by i.created_at desc limit 1
		) as inviter
		from public.assignments a
		where a.id = any (_late)
	) l;
end;
$$;

alter function private.remind_reviewers () OWNER to "postgres";

revoke
execute on function private.remind_reviewers ()
from
	public,
	anon,
	authenticated,
	service_role;

-- paper_reminders: what each person with a review to submit has been sent, and will be, for whoever
-- assigns their role. `remind_at` is null once it is sent or too late to be. It says nothing
-- about whether a review was started.
create or replace function public.paper_reminders (_submission uuid) returns table (
	assignment uuid,
	kind public.review_reminder_kind,
	remind_at timestamp with time zone,
	sent_at timestamp with time zone,
	off boolean,
	message jsonb
) language sql security definer stable
set
	search_path='' as $$
	select m.assignment, m.kind,
		case when m.sent_at is null and (m.kind <> 'due_soon' or a.due_at > now())
			then public._review_remind_at(m.kind, m.since, a.due_at) end,
		m.sent_at, m.off, m.message
	from public.review_reminders m
	join public.assignments a on a.id = m.assignment
	where a.submission = _submission and m.kind <> 'editors'
		and public.can_approve_assignment(_submission, a.role)
		and public._review_outstanding(a.id)
	order by m.assignment, m.kind;
$$;

alter function public.paper_reminders (uuid) OWNER to "postgres";

revoke
execute on function public.paper_reminders (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_reminders (uuid) to authenticated;

-- set_review_reminder: what to remind a reviewer with, null for the venue's usual reminder, and whether
-- to at all. For whoever could change their due date, until it is sent.
create or replace function public.set_review_reminder (
	_assignment uuid,
	_kind public.review_reminder_kind,
	_send boolean,
	_message jsonb
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment;
	if not found or _kind is null or _kind = 'editors' or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot change this reminder' using errcode = '42501';
	end if;
	update public.review_reminders
	set off = not coalesce(_send, true), message = public._checked_message(_message),
		writer = case when public._checked_message(_message) is not null then (select auth.uid()) end
	where assignment = _assignment and kind = _kind and sent_at is null
		and (_kind <> 'due_soon' or _a.due_at > now())
		and public._review_outstanding(_assignment);
	if not found then
		raise exception 'There is no reminder left to change' using errcode = 'RR084';
	end if;
end;
$$;

alter function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_review_reminder (uuid, public.review_reminder_kind, boolean, jsonb) to authenticated;
