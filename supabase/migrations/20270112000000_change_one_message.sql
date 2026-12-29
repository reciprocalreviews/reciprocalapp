-- Changing one email before it is sent, and what someone is reminded with (#59, #295).

alter table public.review_invitations
add column reminder_off boolean not null default false,
add column reminder jsonb default null,
add column reminder_writer uuid default null references public.scholars (id) on delete set null;

create index review_invitations_reminder_writer_index on public.review_invitations using btree (reminder_writer);

-- Who wrote an email that someone changed before sending it, for tracing misuse. Nobody can read it,
-- because the people it was sent to aren't told who that was. Emails in a venue's own wording, or
-- ours, have no row.
create table if not exists public.email_authors (
	email uuid not null primary key references public.emails (id) on delete cascade,
	scholar uuid not null references public.scholars (id) on delete cascade
);

create index email_authors_scholar_index on public.email_authors using btree (scholar);

alter table public.email_authors OWNER to postgres;

alter table public.email_authors ENABLE row LEVEL SECURITY;

revoke all on table public.email_authors
from
	anon,
	authenticated,
	service_role;

-- _checked_message: a subject and message someone wrote for one email, trimmed, or null for none.
-- The limits are venue_email_templates'.
create or replace function public._checked_message (_message jsonb) returns jsonb language plpgsql immutable
set
	search_path='' as $$
declare
	_subject text := btrim(_message ->> 'subject', E' \t\n\r');
	_body text := btrim(_message ->> 'body', E' \t\n\r');
begin
	if _message is null or jsonb_typeof(_message) = 'null' then
		return null;
	end if;
	if coalesce(_subject, '') = '' or char_length(_subject) > 200 or _subject ~ '[\r\n]'
		or coalesce(_body, '') = '' or char_length(_body) > 10000 then
		raise exception 'An email needs a subject and a message' using errcode = 'RR083';
	end if;
	return jsonb_build_object('subject', _subject, 'body', _body);
end;
$$;

alter function public._checked_message (jsonb) OWNER to "postgres";

revoke
execute on function public._checked_message (jsonb)
from
	public,
	anon,
	authenticated,
	service_role;

-- _use_messages: word the emails this transaction queues from here on as someone wrote them, rather
-- than as the venue does. `_messages` has the wording of each email changed, by its template, and
-- `_allowed` the ones the caller lets be changed. use_venue_wording reads it back.
--
-- A setting rather than an argument to every function that queues mail, as app.txn is. Each caller
-- has already decided that this person may send these, and passes null when it is done, so nothing
-- queued afterward takes them. public.queue_email never calls it: it doesn't check who may write
-- to whom, so a message there would let anyone send anyone free text.
create or replace function public._use_messages (_messages jsonb, _allowed text[], _writer uuid) returns void language plpgsql
set
	search_path='' as $$
declare
	_used jsonb := '{}';
	_m record;
begin
	if jsonb_typeof(_messages) = 'object' then
		for _m in select * from jsonb_each(_messages) loop
			if not (_m.key = any (_allowed)) then
				raise exception 'The email % cannot be changed here', _m.key using errcode = '22023';
			end if;
			if public._checked_message(_m.value) is not null then
				_used := _used || jsonb_build_object(
					_m.key, jsonb_build_object('wording', public._checked_message(_m.value), 'writer', _writer)
				);
			end if;
		end loop;
	elsif jsonb_typeof(_messages) <> 'null' then
		raise exception 'Messages are listed by the email they change' using errcode = '22023';
	end if;
	perform set_config('app.messages', _used::text, true);
end;
$$;

alter function public._use_messages (jsonb, text[], uuid) OWNER to "postgres";

revoke
execute on function public._use_messages (jsonb, text[], uuid)
from
	public,
	anon,
	authenticated,
	service_role;

-- _message_for: what _use_messages was given for this email, if anything.
create or replace function public._message_for (_event text) returns jsonb language sql stable
set
	search_path='' as $$
	select nullif(current_setting('app.messages', true), '')::jsonb -> t.template
	from public.email_templates t
	where t.event = _event;
$$;

alter function public._message_for (text) OWNER to "postgres";

revoke
execute on function public._message_for (text)
from
	public,
	anon,
	authenticated,
	service_role;

-- use_venue_wording: give an email about a venue that venue's wording of it, or the one that whoever
-- is sending it wrote.
--
-- A trigger for the reason resolve_venue_reply_to is one: many functions queue mail, and one added
-- later should follow the venue's wording without having to know about it. The wording is copied
-- to the row, so the log still says what was sent after the venue changes it.
create or replace function public.use_venue_wording () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if new.venue is not null and new.wording is null and new.subject is null and new.message is null then
		new.wording := public._message_for(new.event) -> 'wording';
		if new.wording is null then
			select jsonb_build_object('subject', w.subject, 'body', w.body) into new.wording
			from public.email_templates t
			join public.venue_email_templates w on w.template = t.template
			where t.event = new.event and w.venueid = new.venue;
		end if;
	end if;
	return new;
end;
$$;

-- record_email_author: keep who wrote an email that was changed before it was sent. After the
-- insert, because it refers to the row.
create or replace function public.record_email_author () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	insert into public.email_authors (email, scholar)
	select new.id, (m ->> 'writer')::uuid
	from public._message_for(new.event) m
	where m -> 'wording' = new.wording and m ->> 'writer' is not null;
	return null;
end;
$$;

alter function public.record_email_author () OWNER to "postgres";

revoke
execute on function public.record_email_author ()
from
	public,
	anon,
	authenticated,
	service_role;

create or replace trigger record_email_author
after insert on public.emails for each row when (new.wording is not null)
execute function public.record_email_author ();

-- paper_email_wording: the venue's own wording of each email about a paper, for whoever edits the
-- paper or assigns people to it, so that they can see and change what they are about to send.
create or replace function public.paper_email_wording (_submission uuid) returns table (template text, subject text, body text) language plpgsql security definer stable
set
	search_path='' as $$
begin
	return query
	select w.template, w.subject, w.body
	from public.submissions s
	join public.venue_email_templates w on w.venueid = s.venue
	where s.id = _submission and (
		public._edits_submission(_submission)
		or exists (
			select from public.roles r where r.venueid = s.venue and public.can_approve_assignment(_submission, r.id)
		)
	);
end;
$$;

alter function public.paper_email_wording (uuid) OWNER to "postgres";

revoke
execute on function public.paper_email_wording (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_email_wording (uuid) to authenticated;

-- paper_reply_to: where replies to the emails about a paper go, for the same people.
create or replace function public.paper_reply_to (_submission uuid) returns text language sql security definer stable
set
	search_path='' as $$
	select public.venue_reply_to(s.venue)
	from public.submissions s
	where s.id = _submission and (
		public._edits_submission(_submission)
		or exists (
			select from public.roles r where r.venueid = s.venue and public.can_approve_assignment(_submission, r.id)
		)
	);
$$;

alter function public.paper_reply_to (uuid) OWNER to "postgres";

revoke
execute on function public.paper_reply_to (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_reply_to (uuid) to authenticated;

-- The functions that send these emails take the changed ones.
drop function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone);

drop function public.invite_by_email (uuid, uuid, text, text, timestamp with time zone);

drop function public.invite_again (uuid);

drop function public.cancel_invitation (uuid);

drop function public.remove_from_paper (uuid);

drop function public.return_submission (uuid, text);

drop function public.reject_submission (uuid, text, public.desk_reject_refund, text, text);

drop function public.decide_author_change (uuid, boolean, text);

drop function public.settle_disowned (uuid, boolean);

drop function public.allow_new_files (uuid, boolean);

drop function public.paper_invitations (uuid);

-- _remind_at: when someone who hasn't answered is reminded: two days before an answer is wanted, or
-- halfway there if they had less than four days.
create or replace function public._remind_at (
	_created_at timestamp with time zone,
	_reply_by timestamp with time zone
) returns timestamp with time zone language sql stable
set
	search_path='' as $$
	select _reply_by - least(interval '2 days', (_reply_by - _created_at) / 2);
$$;

alter function public._remind_at (
	timestamp with time zone,
	timestamp with time zone
) OWNER to "postgres";

revoke
execute on function public._remind_at (
	timestamp with time zone,
	timestamp with time zone
)
from
	public,
	anon,
	authenticated,
	service_role;

-- invite_to_review: ask someone with an account to take a role on a paper. They needn't volunteer
-- for the venue. Whoever may assign the role may ask. The top role is assigned directly instead.
--
-- Someone who can't be asked is refused the same way whether they wrote the paper or have a conflict
-- with it (RR076), because the person asking may not be allowed to know its authors.
create or replace function public.invite_to_review (
	_submission uuid,
	_role uuid,
	_scholar uuid,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_id uuid;
begin
	perform public._check_inviting(_submission, _role, _due_at);
	if not exists (select from public.scholars sc where sc.id = _scholar) or public._is_recused(_submission, _scholar) then
		raise exception 'This person cannot be asked to review this submission' using errcode = 'RR076';
	end if;
	if exists (
		select from public.assignments a where a.submission = _submission and a.scholar = _scholar and a.approved
	) or exists (
		-- Or at their address, from before they had an account.
		select from public.review_invitations i
		where i.submission = _submission and i.status = 'invited'
			and (i.scholar = _scholar or i.email = (select lower(sc.email) from public.scholars sc where sc.id = _scholar))
	) then
		raise exception 'This person is already assigned or invited' using errcode = 'RR077';
	end if;

	insert into public.review_invitations (submission, role, scholar, inviter, reply_by, due_at)
	values (_submission, _role, _scholar, (select auth.uid()), public._reply_by(_submission), _due_at)
	returning id into _id;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	perform public._write_to_invitee(_id, 'ReviewInvited');
	perform public._use_messages(null, '{}', null);
	return _id;
end;
$$;

alter function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb) OWNER to "postgres";

revoke
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_to_review (uuid, uuid, uuid, timestamp with time zone, jsonb) to authenticated;

-- invite_by_email: ask someone without an account, by name and address. If the address turns out to
-- be an account's, that account is invited instead. Refuses an address listed among the paper's
-- authors, or that already said it has a conflict, in the same words as invite_to_review.
create or replace function public.invite_by_email (
	_submission uuid,
	_role uuid,
	_name text,
	_email text,
	_due_at timestamp with time zone,
	_messages jsonb default null
) returns uuid language plpgsql security definer
set
	search_path='' as $$
declare
	_address text := lower(btrim(coalesce(_email, ''), E' \t\n\r'));
	_called text := btrim(coalesce(_name, ''), E' \t\n\r');
	_scholar uuid;
	_id uuid;
begin
	perform public._check_inviting(_submission, _role, _due_at);
	select sc.id into _scholar from public.scholars sc where lower(sc.email) = _address order by sc.id limit 1;
	if found then
		return public.invite_to_review(_submission, _role, _scholar, _due_at, _messages);
	end if;
	if _called = '' or char_length(_called) > 200 or char_length(_address) > 320
		or _address !~ '^[^@\s,]+@[^@\s,]+\.[^@\s,]+$' then
		raise exception 'Someone without an account needs a name and an email address' using errcode = 'RR081';
	end if;
	if exists (
		select from public.submission_people p where p.submission = _submission and lower(p.email) = _address
	) or exists (
		select from public.review_invitations i
		where i.submission = _submission and i.email = _address and i.status = 'conflicted'
	) then
		raise exception 'This person cannot be asked to review this submission' using errcode = 'RR076';
	end if;
	if exists (
		select from public.review_invitations i
		where i.submission = _submission and i.email = _address and i.status = 'invited'
	) then
		raise exception 'This person is already assigned or invited' using errcode = 'RR077';
	end if;
	-- Each goes to an address someone typed, so there is an end to them. Only these have a name.
	if (select count(*) from public.review_invitations i where i.submission = _submission and i.name <> '') >= 50 then
		raise exception 'This submission has had as many invitations by email as it can' using errcode = 'RR082';
	end if;

	insert into public.review_invitations (submission, role, name, email, inviter, reply_by, due_at)
	values (_submission, _role, _called, _address, (select auth.uid()), public._reply_by(_submission), _due_at)
	returning id into _id;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	-- An invitation nobody receives is worse than none.
	if not public._write_to_invitee(_id, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
	perform public._use_messages(null, '{}', null);
	return _id;
end;
$$;

alter function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_by_email (
	uuid,
	uuid,
	text,
	text,
	timestamp with time zone,
	jsonb
) to authenticated;

-- invite_again: email someone without an account another link, if the first went astray. The earlier
-- ones keep working.
create or replace function public.invite_again (_invitation uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot send this invitation' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	if _i.email is null then
		raise exception 'There is nobody to email here' using errcode = 'RR055';
	end if;
	if exists (
		select from public.review_invitation_links l
		where l.invitation = _invitation and l.created_at > now() - interval '1 minute'
	) then
		raise exception 'They were emailed less than a minute ago' using errcode = 'RR054';
	end if;
	perform public._use_messages(_messages, array['ReviewInvited'], (select auth.uid()));
	if not public._write_to_invitee(_invitation, 'ReviewInvited') then
		raise exception 'This site cannot email links' using errcode = 'RR080';
	end if;
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.invite_again (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.invite_again (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.invite_again (uuid, jsonb) to authenticated;

-- cancel_invitation: take back an unanswered invitation.
create or replace function public.cancel_invitation (_invitation uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot cancel this invitation' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	perform public._use_messages(_messages, array['ReviewInvitationCancelled'], (select auth.uid()));
	perform public._cancel_invitations(array[_invitation]);
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.cancel_invitation (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.cancel_invitation (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.cancel_invitation (uuid, jsonb) to authenticated;

-- remove_from_paper: take someone who hasn't been paid off a paper reviewed here. They can be
-- invited again, but not put back without being asked.
create or replace function public.remove_from_paper (_assignment uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot remove this assignment' using errcode = '42501';
	end if;
	if not _a.approved or _a.completed or not public._invites_reviewers(_a.submission)
		or (select r.priority from public.roles r where r.id = _a.role) = 0 then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	perform public._use_messages(_messages, array['RemovedFromPaper'], (select auth.uid()));
	delete from public.assignments where id = _assignment;
	update public.review_invitations set status = 'cancelled'
	where submission = _a.submission and role = _a.role and scholar = _a.scholar and status = 'accepted';
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'RemovedFromPaper', sc.id, null, s.venue, sc.email, null, null,
		jsonb_build_array(s.title, v.title, r.name)
	from public.scholars sc
	join public.submissions s on s.id = _a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _a.role
	where sc.id = _a.scholar and sc.email is not null and sc.id is distinct from (select auth.uid());
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.remove_from_paper (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.remove_from_paper (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.remove_from_paper (uuid, jsonb) to authenticated;

-- return_submission: send a paper back to its authors with a letter saying what to correct. It
-- closes to volunteers and has to be checked again. Refused once anyone below the top role is
-- assigned (RR071), because by then it needs a decision.
create or replace function public.return_submission (
	_submission uuid,
	_letter text,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can return it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'checked']::public.submission_stage[]);
	-- An approval in progress finishes first, and counts; a later one is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Returning a paper needs a letter to its authors' using errcode = 'RR051';
	end if;

	insert into public.submission_letters (submission, kind, body, writer)
	values (_submission, 'returned', btrim(_letter, E' \t\n\r'), (select auth.uid()));
	update public.submissions set stage = 'returned', offers_closed = true where id = _submission;
	update public.submission_checks set checked_at = null, checker = null where submission = _submission;
	perform public._use_messages(_messages, array['PaperReturned'], (select auth.uid()));
	perform public._tell_authors(_submission, 'PaperReturned', null, '');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.return_submission (uuid, text, jsonb) OWNER to "postgres";

revoke
execute on function public.return_submission (uuid, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.return_submission (uuid, text, jsonb) to authenticated;

-- An editor turns a paper down before anyone reviews it. In one step this sends their letter,
-- refunds the authors as `_refund` says, pays the paper's editor and marks it done. It is allowed
-- until someone below the top role is assigned, including while its authors have it to correct.
--
-- `tokens` in the result says what became of what was paid: `returned` in whole or part, `waiting`
-- for an admin to approve because the reserve is short, `kept`, or `none` was paid. The rest is
-- what _finish_submission returned, or a status of `waiting` when it wasn't called: refunds come
-- before the editor's pay, so while they wait the paper stays open for its editor to mark done.
create or replace function public.reject_submission (
	_submission uuid,
	_letter text,
	_refund public.desk_reject_refund,
	_payment_purpose_template text,
	_mint_purpose_template text,
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_s public.submissions;
	_v public.venues;
	_keep integer;
	_paid jsonb;
	_back jsonb;
	_tokens text;
	_purpose text;
	_reason text := 'The submission was rejected without review.';
	_result jsonb;
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can reject it' using errcode = '42501';
	end if;
	perform public._paper_at_stage(_submission, array['submitted', 'returned', 'checked']::public.submission_stage[]);
	select * into _s from public.submissions where id = _submission;
	select * into _v from public.venues where id = _s.venue;
	-- Locked, so an assignment or a payment under way either counts or is refused.
	perform from public.assignments a where a.submission = _submission order by a.id for update;
	perform from public.transactions t where t.id = any (_s.transactions) order by t.id for update;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and (a.approved or a.completed) and r.priority > 0
	) then
		raise exception 'Someone is already assigned to this paper' using errcode = 'RR071';
	end if;
	if coalesce(btrim(_letter, E' \t\n\r'), '') = '' or char_length(btrim(_letter, E' \t\n\r')) > 20000 then
		raise exception 'Rejecting a paper needs a letter to its authors' using errcode = 'RR051';
	end if;
	if exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) is null
	) then
		raise exception 'The venue has not set what this paper''s editor is paid' using errcode = 'RR073';
	end if;

	_keep := case coalesce(_refund, _v.desk_reject_refund)
		when 'full' then 0
		when 'none' then 2147483647
		else public._editors_pay(_submission)
	end;
	select coalesce(jsonb_object_agg(k.scholar, k.paid), '{}'::jsonb) into _paid
	from (select x.scholar, sum(x.paid) as paid from public._kept_shares(_submission, _keep) x group by x.scholar) k;

	insert into public.submission_letters (submission, kind, body, writer)
	values (_submission, 'rejected', btrim(_letter, E' \t\n\r'), _caller);
	update public.submissions set stage = 'rejected', offers_closed = true where id = _submission;
	update public.author_change_requests
	set status = 'cancelled', decided_at = now()
	where submission = _submission and status = 'proposed';

	_purpose := 'Refund for rejected submission ' || _s.externalid;
	begin
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, true, _keep);
		_tokens := 'returned';
	exception when sqlstate 'RR003' then
		perform set_config('app.txn', '', true);
		_back := public._refund_authors(_submission, _caller, _purpose, _reason, false, _keep);
		_tokens := 'waiting';
	end;
	if _paid = '{}'::jsonb then
		_tokens := 'none';
	elsif not exists (select from jsonb_each_text(_back) b where b.value::integer > 0) then
		_tokens := 'kept';
	end if;

	if _tokens = 'waiting' then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select 'RefundNeedsApproval', sc.id, null, _v.id, sc.email, null, null,
			jsonb_build_array(_s.externalid, _v.title, coalesce(_v.slug, _v.id::text))
		from public.scholars sc
		where sc.id = any (_v.admins) and sc.email is not null
			and (sc.id = any (_s.authors) or not public._is_recused(_submission, sc.id));
	end if;
	perform public._use_messages(_messages, array['PaperRejected'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'PaperRejected', sc.id, null, _v.id, sc.email, null, null,
		jsonb_build_array(
			_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text,
			case when _tokens = 'returned' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			case when _tokens = 'waiting' then coalesce(nullif(_back ->> sc.id::text, '0'), '') else '' end,
			coalesce(nullif(((_paid ->> sc.id::text)::integer - (_back ->> sc.id::text)::integer)::text, '0'), '')
		)
	from public.scholars sc
	where sc.id = any (_s.authors) and sc.email is not null;
	perform public._use_messages(null, '{}', null);
	-- Whoever was handling it, when someone else rejected it.
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select distinct on (sc.id) 'PaperRejectedByOther', sc.id, null::uuid, _v.id, sc.email, null, null,
		jsonb_build_array(_s.title, _v.title, coalesce(_v.slug, _v.id::text), _submission::text)
	from public.assignments a
	join public.roles r on r.id = a.role
	join public.scholars sc on sc.id = a.scholar
	where a.submission = _submission and a.approved and r.priority = 0 and a.scholar <> _caller
		and sc.email is not null and not public._is_recused(_submission, a.scholar);

	if _tokens = 'waiting' and exists (
		select from public.assignments a
		join public.roles r on r.id = a.role
		where a.submission = _submission and a.approved and not a.completed and r.priority = 0
			and public._assignment_pay(a.id) > 0
	) then
		_result := jsonb_build_object('status', 'waiting');
	else
		_result := public._finish_submission(_submission, _caller, _payment_purpose_template, _mint_purpose_template);
	end if;
	return _result || jsonb_build_object('tokens', _tokens);
end;
$$;

alter function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
) OWNER to "postgres";

revoke
execute on function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
)
from
	public,
	anon,
	service_role;

grant
execute on function public.reject_submission (
	uuid,
	text,
	public.desk_reject_refund,
	text,
	text,
	jsonb
) to authenticated;

-- decide_author_change: an editor of the paper approves or declines a request. Never someone it
-- would make an author.
create or replace function public.decide_author_change (
	_request uuid,
	_approve boolean,
	_response text,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_r public.author_change_requests;
	_list jsonb;
begin
	select r.submission into _submission from public.author_change_requests r where r.id = _request;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can decide this' using errcode = '42501';
	end if;
	-- The paper before the request, as every other change to either takes them.
	perform public._open_paper(_submission);
	select * into _r from public.author_change_requests where id = _request for update;
	if _r.status <> 'proposed' then
		raise exception 'This request was already settled' using errcode = 'RR058';
	end if;
	if exists (select from jsonb_to_recordset(_r.people) as n (scholar uuid) where n.scholar = _caller) then
		raise exception 'This request would make you an author, so another editor must decide it' using errcode = '42501';
	end if;

	perform public._use_messages(_messages, array['AuthorChangeApproved','AuthorChangeDeclined','AuthorRemoved','AuthorListed','AuthorInvited'], (select auth.uid()));
	if _approve then
		_list := public._checked_authors(_submission, _r.people);
		_r.previous := public._author_list(_submission);
		perform public._apply_authors(_submission, _list, _r.proposer);
		-- As they are now, so that everyone it added is known by their row, which erasure needs.
		_list := public._author_list(_submission);
		perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
	else
		perform public._tell_authors(_submission, 'AuthorChangeDeclined', null, '');
	end if;
	perform public._use_messages(null, '{}', null);
	update public.author_change_requests
	set status = case when _approve then 'approved'::public.author_change_status else 'declined' end,
		previous = _r.previous, people = coalesce(_list, _r.people),
		decider = _caller, decided_at = now(), response = coalesce(btrim(_response), '')
	where id = _request;
end;
$$;

alter function public.decide_author_change (uuid, boolean, text, jsonb) OWNER to "postgres";

revoke
execute on function public.decide_author_change (uuid, boolean, text, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.decide_author_change (uuid, boolean, text, jsonb) to authenticated;

-- settle_disowned: an editor answers someone who says they did not write a paper, by removing them,
-- which is logged like any other change, or by keeping them listed.
create or replace function public.settle_disowned (
	_person uuid,
	_remove boolean,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_caller uuid := (select auth.uid());
	_submission uuid;
	_previous jsonb;
	_list jsonb;
begin
	select p.submission into _submission from public.submission_people p where p.id = _person;
	if _submission is null or not public._edits_submission(_submission) then
		raise exception 'Only an editor of this paper can settle this' using errcode = '42501';
	end if;
	perform public._open_paper(_submission);
	if not exists (select from public.submission_people where id = _person and disowned_at is not null) then
		raise exception 'This was already settled' using errcode = 'RR058';
	end if;
	if not _remove then
		update public.submission_people set disowned_at = null where id = _person;
		return;
	end if;
	_previous := public._author_list(_submission);
	select coalesce(jsonb_agg(p.value order by p.ordinality), '[]'::jsonb) into _list
	from jsonb_array_elements(_previous) with ordinality as p
	where p.value ->> 'id' <> _person::text;
	_list := public._checked_authors(_submission, _list);
	perform public._use_messages(_messages, array['AuthorChangeApproved'], (select auth.uid()));
	perform public._apply_authors(_submission, _list, null);
	insert into public.author_change_requests (submission, proposer, previous, people, status, decider, decided_at)
	values (_submission, _caller, _previous, public._author_list(_submission), 'approved', _caller, now());
	perform public._tell_authors(_submission, 'AuthorChangeApproved', null, '');
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.settle_disowned (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.settle_disowned (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.settle_disowned (uuid, boolean, jsonb) to authenticated;

-- Let a paper's authors send one new file although a reviewer is assigned, or stop letting them.
create or replace function public.allow_new_files (
	_submission uuid,
	_allow boolean,
	_messages jsonb default null
) returns void language plpgsql security definer
set
	search_path='' as $function$
begin
	if not public._edits_submission(_submission) then
		raise exception 'Only a paper''s editors can unlock its files' using errcode = '42501';
	end if;
	perform from public.submissions where id = _submission for update;
	-- Nothing to do if it is already so, or if its files are not locked in the first place.
	if public._files_status(_submission) <> (case when _allow then 'locked' else 'allowed' end)::public.paper_files_status then
		return;
	end if;
	update public.submissions set new_files_allowed = _allow where id = _submission;
	if _allow then
	perform public._use_messages(_messages, array['NewFilesAllowed'], (select auth.uid()));
		perform public._tell_authors(_submission, 'NewFilesAllowed', null, '');
	perform public._use_messages(null, '{}', null);
	end if;
end;
$function$;

alter function public.allow_new_files (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.allow_new_files (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.allow_new_files (uuid, boolean, jsonb) to authenticated;

-- The invitations to review a paper that whoever assigns those roles needs to see: the latest to
-- each person, unless it was cancelled or accepted, which makes it an assignment. One that was
-- accepted from an emailed link is still listed, for the name it was sent to, because the account
-- that accepted may not be that person's. `remind_at` is null once there is
-- no reminder left to send, and says when it would have gone if it was turned off.
create or replace function public.paper_invitations (_submission uuid) returns table (
	id uuid,
	role uuid,
	scholar uuid,
	name text,
	email text,
	status public.review_invitation_status,
	note text,
	created_at timestamp with time zone,
	reply_by timestamp with time zone,
	due_at timestamp with time zone,
	reminded_at timestamp with time zone,
	delivery text,
	remind_at timestamp with time zone,
	reminder_off boolean,
	reminder jsonb
) language sql security definer stable
set
	search_path='' as $$
	select l.id, l.role, l.scholar, l.name, l.email, l.status, l.note, l.created_at, l.reply_by, l.due_at, l.reminded_at,
		(
			select e.delivery
			from public.review_invitation_links k
			join public.emails e on e.id = k.email_id
			where k.invitation = l.id and l.status = 'invited'
			order by k.created_at desc
			limit 1
		),
		case when l.status = 'invited' and l.reminded_at is null and l.reply_by > now()
			then public._remind_at(l.created_at, l.reply_by) end,
		l.reminder_off,
		l.reminder
	from (
		select distinct on (i.role, coalesce(i.scholar::text, i.email)) i.*
		from public.review_invitations i
		where i.submission = _submission and coalesce(i.scholar::text, i.email) is not null
		order by i.role, coalesce(i.scholar::text, i.email), i.created_at desc
	) l
	where (l.status in ('invited', 'declined', 'conflicted') or (l.status = 'accepted' and l.name <> ''))
		and public.can_approve_assignment(_submission, l.role)
	order by l.created_at;
$$;

alter function public.paper_invitations (uuid) OWNER to "postgres";

revoke
execute on function public.paper_invitations (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.paper_invitations (uuid) to authenticated;

-- set_reminder: what to remind someone with, null for the venue's usual reminder, and whether to at
-- all. For whoever could cancel the invitation, until it is sent.
create or replace function public.set_reminder (_invitation uuid, _send boolean, _message jsonb) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	select * into _i from public.review_invitations where id = _invitation for update;
	if not found or not public.can_approve_assignment(_i.submission, _i.role) then
		raise exception 'You cannot change this reminder' using errcode = '42501';
	end if;
	if _i.status <> 'invited' then
		raise exception 'This invitation has been answered' using errcode = 'RR079';
	end if;
	if _i.reminded_at is not null or _i.reply_by <= now() then
		raise exception 'There is no reminder left to change' using errcode = 'RR084';
	end if;
	update public.review_invitations
	set reminder_off = not coalesce(_send, true), reminder = public._checked_message(_message),
		reminder_writer = case when public._checked_message(_message) is not null then (select auth.uid()) end
	where id = _invitation;
end;
$$;

alter function public.set_reminder (uuid, boolean, jsonb) OWNER to "postgres";

revoke
execute on function public.set_reminder (uuid, boolean, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_reminder (uuid, boolean, jsonb) to authenticated;

-- accept_offer: assign someone who offered to take a role on a paper reviewed here, or had been
-- declined, and tell them there is something to confirm before its files open. The rules on
-- approving an assignment are the table's triggers.
create or replace function public.accept_offer (_assignment uuid, _messages jsonb default null) returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_a public.assignments;
begin
	select * into _a from public.assignments where id = _assignment for update;
	if not found or not public.can_approve_assignment(_a.submission, _a.role) then
		raise exception 'You cannot approve this assignment' using errcode = '42501';
	end if;
	if _a.approved or _a.completed or not exists (
		select from public.submissions s
		join public.roles r on r.id = _a.role
		where s.id = _a.submission and s.hosted and r.priority > 0
	) then
		raise exception 'This paper has moved on since' using errcode = 'RR070';
	end if;
	update public.assignments set approved = true where id = _assignment;
	perform public._use_messages(_messages, array['ReviewOfferAccepted'], (select auth.uid()));
	insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
	select 'ReviewOfferAccepted', sc.id, null, v.id, sc.email, null, null,
		jsonb_build_array(s.title, r.name, coalesce(v.slug, v.id::text), s.id::text)
	from public.scholars sc
	join public.submissions s on s.id = _a.submission
	join public.venues v on v.id = s.venue
	join public.roles r on r.id = _a.role
	where sc.id = _a.scholar and sc.email is not null;
	perform public._use_messages(null, '{}', null);
end;
$$;

alter function public.accept_offer (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.accept_offer (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.accept_offer (uuid, jsonb) to authenticated;

-- Remind people who haven't answered, once (_remind_at), unless that was turned off
-- (set_reminder). Someone invited by address gets a new link. Nobody is reminded after the date, or about a paper they turn out to have a conflict with. Run hourly by the
-- `remind-invitees` cron job, so that someone given a day isn't missed.
create or replace function private.remind_invitees () returns void language plpgsql security definer
set
	search_path='' as $$
declare
	_i public.review_invitations;
begin
	for _i in
		select i.* from public.review_invitations i
		where i.status = 'invited' and i.reminded_at is null and not i.reminder_off and i.reply_by > now()
			and now() >= public._remind_at(i.created_at, i.reply_by)
			and not public._is_recused(i.submission, i.scholar)
		order by i.reply_by
		for update skip locked
	loop
		perform public._use_messages(jsonb_build_object('ReviewReminder', _i.reminder), array['ReviewReminder'], _i.reminder_writer);
		if public._write_to_invitee(_i.id, 'ReviewReminder') then
			update public.review_invitations set reminded_at = now() where id = _i.id;
		else
			raise warning 'remind_invitees: nothing could be sent for invitation %', _i.id;
		end if;
	end loop;
	perform public._use_messages(null, '{}', null);
end;
$$;

-- erasures after a restore.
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

--
-- SECURITY DEFINER so it can read across tables whose policies would otherwise
-- hide a scholar's own assignments from them (venue anonymity rules are about
-- other people seeing them, not about them seeing themselves), with the same
-- self-or-steward check as erasure.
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
