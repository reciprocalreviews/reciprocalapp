--------------------------------------
-- Schema
--
-- A venue's own wording of the emails sent for it (#59, #295). Without one, an email goes out in
-- ours, from supabase/functions/_shared/templates.ts.
-- Which emails a venue can reword, and whose wording each uses: an invitation reads the same to
-- someone with an account and someone without. A generated copy of VenueEmails in templates.ts, made
-- by src/email/wordingSeeds.ts and compared with it by src/email/wording.unit.ts.
create table if not exists public.email_templates (
	event text not null primary key,
	template text not null
);

create table if not exists public.venue_email_templates (
	id uuid default gen_random_uuid() not null primary key,
	venueid uuid not null references public.venues (id) on delete cascade,
	template text not null,
	-- Plain text and Markdown, with names such as {paper} where values go
	subject text not null constraint venue_email_templates_subject_check check (
		char_length(btrim(subject)) between 1 and 200
		and subject!~'[\r\n]'
	),
	body text not null constraint venue_email_templates_body_check check (char_length(btrim(body)) between 1 and 10000),
	constraint venue_email_templates_venue_template_unique unique (venueid, template)
);

-- Who wrote an email that someone changed before sending it, for tracing misuse. Nobody can read it,
-- because the people it was sent to aren't told who that was. Emails in a venue's own wording, or
-- ours, have no row.
create table if not exists public.email_authors (
	email uuid not null primary key references public.emails (id) on delete cascade,
	scholar uuid not null references public.scholars (id) on delete cascade
);

create index email_authors_scholar_index on public.email_authors using btree (scholar);

--------------------------------------
-- Security
alter table public.email_authors OWNER to postgres;

alter table public.email_authors ENABLE row LEVEL SECURITY;

revoke all on table public.email_authors
from
	anon,
	authenticated,
	service_role;

alter table public.email_templates OWNER to postgres;

alter table public.venue_email_templates OWNER to postgres;

alter table public.email_templates ENABLE row LEVEL SECURITY;

alter table public.venue_email_templates ENABLE row LEVEL SECURITY;

-- Read by the functions below, and by nobody else.
revoke all on table public.email_templates
from
	anon,
	authenticated,
	service_role;

revoke all on table public.venue_email_templates
from
	anon,
	authenticated,
	service_role;

-- Written only through save_email_template and reset_email_template.
grant
select
	on table public.venue_email_templates to authenticated;

create policy "admins can view their venue's email wording" on public.venue_email_templates for
select
	to authenticated using (public.isAdmin (venueid));

--------------------------------------
-- Functions
-- save_email_template: an admin words one of their venue's emails. Every email of that kind queued
-- from then on uses it; those already queued keep what they had.
create or replace function public.save_email_template (
	_venue uuid,
	_template text,
	_subject text,
	_body text
) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only an admin of the venue can word its emails' using errcode = '42501';
	end if;
	if not exists (select from public.email_templates t where t.template = _template) then
		raise exception 'No email % can be reworded', _template using errcode = '22023';
	end if;
	insert into public.venue_email_templates (venueid, template, subject, body)
	values (_venue, _template, btrim(_subject), btrim(_body))
	on conflict (venueid, template) do update set subject = excluded.subject, body = excluded.body;
end;
$$;

alter function public.save_email_template (uuid, text, text, text) OWNER to "postgres";

revoke
execute on function public.save_email_template (uuid, text, text, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.save_email_template (uuid, text, text, text) to authenticated;

-- reset_email_template: go back to our wording.
create or replace function public.reset_email_template (_venue uuid, _template text) returns void language plpgsql security definer
set
	search_path='' as $$
begin
	if not public.isAdmin(_venue) then
		raise exception 'Only an admin of the venue can word its emails' using errcode = '42501';
	end if;
	delete from public.venue_email_templates w where w.venueid = _venue and w.template = _template;
end;
$$;

alter function public.reset_email_template (uuid, text) OWNER to "postgres";

revoke
execute on function public.reset_email_template (uuid, text)
from
	public,
	anon,
	service_role;

grant
execute on function public.reset_email_template (uuid, text) to authenticated;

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

alter function public.use_venue_wording () OWNER to "postgres";

revoke
execute on function public.use_venue_wording ()
from
	public,
	anon,
	authenticated,
	service_role;

create or replace trigger use_venue_wording
before insert on public.emails for each row
execute function public.use_venue_wording ();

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

-- venue_email_wording: the venue's own wording of each email, for whoever sends any about the
-- venue rather than about one paper: its admins, its editors, and those who staff a role. As
-- paper_email_wording is for a paper's.
create or replace function public.venue_email_wording (_venue uuid) returns table (template text, subject text, body text) language sql security definer stable
set
	search_path='' as $$
	select w.template, w.subject, w.body
	from public.venue_email_templates w
	where w.venueid = _venue and (
		public.isSteward()
		or public.isAdmin(_venue)
		or exists (select from public.roles r where r.venueid = _venue and public.can_staff_role(r.id))
	);
$$;

alter function public.venue_email_wording (uuid) OWNER to "postgres";

revoke
execute on function public.venue_email_wording (uuid)
from
	public,
	anon,
	service_role;

grant
execute on function public.venue_email_wording (uuid) to authenticated;

-- _notice_venue: the venue of an email about a venue rather than about one paper, if the caller
-- may send it to all of these people, and otherwise null (#328). `_about` is the role, for one
-- about a role; the transaction, for one about a transaction; and otherwise the venue.
--
-- With `_sent`, what the email says must also be true by now, since it follows the action. Without
-- it, the action hasn't happened yet, so only the caller is checked.
create or replace function public._notice_venue (
	_event text,
	_about uuid,
	_scholars uuid[],
	_sent boolean
) returns uuid language plpgsql security definer stable
set
	search_path='' as $$
declare
	_me uuid := (select auth.uid());
	_role public.roles;
	_venue public.venues;
	_t public.transactions;
	_may boolean;
	_true boolean;
	_to uuid[];
begin
	if _event in ('RoleInvite', 'RoleEnrolled', 'RoleRemoved', 'RoleDeleted', 'RolePriorityChanged') then
		select * into _role from public.roles where id = _about;
		select * into _venue from public.venues where id = _role.venueid;
		_may := case
			when _event in ('RoleInvite', 'RoleEnrolled') then public.can_staff_role(_role.id)
			when _event = 'RoleRemoved' then public.isAdmin(_venue.id) or public.isPriorityZero(_venue.id)
			else public.isAdmin(_venue.id)
		end;
		-- The others are sent by the function that makes the change.
		_true := _event = 'RoleInvite' or (_event = 'RolePriorityChanged' and _role.priority = 0);
		_to := array(
			select v.scholarid from public.volunteers v
			where v.roleid = _role.id
				and v.accepted = case when _event = 'RoleInvite' then 'invited' else 'accepted' end::public.invited
		);
	elsif _event in ('TransactionApproved', 'TransactionDeclinedVenue') then
		select * into _t from public.transactions where id = _about;
		select * into _venue from public.venues where id = coalesce(_t.from_venue, _t.to_venue);
		_may := public.isAdmin(_venue.id) and (_t.submission is null or not public.is_recused(_t.submission));
		_true := _t.status = case when _event = 'TransactionApproved' then 'approved' else 'declined' end::public.transaction_status;
		_to := array[_t.creator];
	else
		select * into _venue from public.venues where id = _about;
		if _event in ('SubmissionsAssigned', 'SubmissionsAssignedEditor') then
			_may := exists (select from public.roles r where r.venueid = _venue.id and public.can_staff_role(r.id));
			_true := true;
			-- Only through papers the caller has no conflict with, so that asking doesn't say who
			-- is on one they do.
			_to := array(
				select a.scholar from public.assignments a
				where a.venue = _venue.id and a.scholar = any(_scholars) and a.approved
					and public.can_staff_role(a.role) and not public.is_recused(a.submission)
			);
		elsif _event = 'SubmissionsNeedEditors' then
			_may := public.isAdmin(_venue.id) or public.isPriorityZero(_venue.id);
			_true := true;
		elsif _event in (
			'VenueAdminAdded', 'VenueAdminRemoved', 'VenueDeactivated', 'VenueReactivated', 'VenueAddressChanged'
		) then
			_may := public.isAdmin(_venue.id) or public.isSteward();
			_true := case _event
				when 'VenueDeactivated' then _venue.inactive is not null
				when 'VenueReactivated' then _venue.inactive is null
				when 'VenueAddressChanged' then _venue.slug is not null
				else false
			end;
		else
			raise exception 'The email % cannot be sent this way', _event using errcode = '22023';
		end if;
		if _to is null then
			_to := _venue.admins || array(
				select v.scholarid from public.volunteers v
				join public.roles r on r.id = v.roleid
				where r.venueid = _venue.id and r.priority = 0 and v.active and v.accepted = 'accepted'
			);
		end if;
	end if;
	if _me is null or _may is not true then
		return null;
	end if;
	if _sent and (
		_true is not true or coalesce(cardinality(_scholars), 0) = 0 or not (_scholars <@ _to)
	) then
		return null;
	end if;
	return _venue.id;
end;
$$;

alter function public._notice_venue (text, uuid, uuid[], boolean) OWNER to "postgres";

revoke
execute on function public._notice_venue (text, uuid, uuid[], boolean)
from
	public,
	anon,
	authenticated,
	service_role;

-- send_venue_notice: email people about a role, a transaction or the venue itself, in words
-- written for this once (#328). As send_venue_email is for a paper: it asks who is calling and
-- whom they write to, which public.queue_email doesn't, and then queues through it.
create or replace function public.send_venue_notice (
	_event text,
	_args text[],
	_scholars uuid[],
	_about uuid,
	_messages jsonb
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_venue uuid := public._notice_venue(_event, _about, _scholars, true);
	_sent jsonb;
begin
	if _venue is null then
		raise exception 'You cannot email these people about this' using errcode = '42501';
	end if;
	perform public._use_messages(
		_messages, array(select t.template from public.email_templates t where t.event = _event), (select auth.uid())
	);
	_sent := public.queue_email(_event, _args, _scholars, null, _venue, null);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.send_venue_notice (text, text[], uuid[], uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.send_venue_notice (text, text[], uuid[], uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_venue_notice (text, text[], uuid[], uuid, jsonb) to authenticated;

-- set_venue_admins: replace a venue's admins, and tell whoever that adds or removes.
--
-- Here rather than an update the app follows with an email, because someone who removes
-- themselves is no longer an admin when the email would be sent.
create or replace function public.set_venue_admins (
	_venue uuid,
	_admins uuid[],
	_messages jsonb default null
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_me uuid := (select auth.uid());
	_v public.venues;
	_next uuid[];
	_added jsonb;
	_removed jsonb;
begin
	select * into _v from public.venues where id = _venue for update;
	if _me is null or not found or not (_me = any(_v.admins) or public.isSteward()) then
		raise exception 'Only an admin of the venue can change its admins' using errcode = '42501';
	end if;
	-- Each once, in the order given: the first is who replies go to.
	_next := array(
		select x from unnest(_admins) with ordinality as a (x, n) group by x order by min(n)
	);
	update public.venues set admins = _next where id = _venue;

	perform public._use_messages(_messages, array['VenueAdminAdded', 'VenueAdminRemoved'], _me);
	_added := public.queue_email(
		'VenueAdminAdded', array[_v.title, coalesce(_v.slug, _v.id::text)],
		array(select unnest(_next) except select unnest(_v.admins)), null, _venue, null
	);
	_removed := public.queue_email(
		'VenueAdminRemoved', array[_v.title],
		array(select unnest(_v.admins) except select unnest(_next)), null, _venue, null
	);
	perform public._use_messages(null, '{}', null);
	return jsonb_build_object('added', _added, 'removed', _removed);
end;
$$;

alter function public.set_venue_admins (uuid, uuid[], jsonb) OWNER to "postgres";

revoke
execute on function public.set_venue_admins (uuid, uuid[], jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.set_venue_admins (uuid, uuid[], jsonb) to authenticated;

-- delete_role: delete a role, and tell everyone who held it. Their volunteer records go with it,
-- so afterward nothing says who they were.
create or replace function public.delete_role (_role uuid, _messages jsonb default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_r public.roles;
	_v public.venues;
	_held uuid[];
	_sent jsonb;
begin
	select * into _r from public.roles where id = _role for update;
	if not found or not public.isAdmin(_r.venueid) then
		raise exception 'Only an admin of the venue can delete its roles' using errcode = '42501';
	end if;
	select * into _v from public.venues where id = _r.venueid;
	_held := array(
		select distinct v.scholarid from public.volunteers v where v.roleid = _role and v.accepted = 'accepted'
	);
	delete from public.roles where id = _role;

	perform public._use_messages(_messages, array['RoleDeleted'], (select auth.uid()));
	_sent := public.queue_email(
		'RoleDeleted', array[_r.name, _v.title, coalesce(_v.slug, _v.id::text)], _held, null, _v.id, null
	);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.delete_role (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.delete_role (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.delete_role (uuid, jsonb) to authenticated;

-- send_venue_email: email people about their part in a paper, in words written for this once (#328).
--
-- For the emails that an editor's action has the app queue after it. public.queue_email takes no
-- message because it doesn't ask who is calling or whom they write to; this asks both, and then
-- queues through it, so that verified addresses, silenced notices and replies work the same.
--
-- About someone's work on the paper, the caller must be able to assign it, and the work must be in
-- the state the email describes. About the paper being done, they must edit it, and write only to
-- its authors.
create or replace function public.send_venue_email (
	_event text,
	_args text[],
	_scholars uuid[],
	_submission uuid,
	_messages jsonb
) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_s public.submissions;
	_allowed boolean;
	_sent jsonb;
begin
	select * into _s from public.submissions where id = _submission;
	if _event in (
		'AssignmentApproved', 'AssignmentRemoved', 'OfferDeclined', 'ClaimDeclined', 'WorkCompensated'
	) then
		select bool_and(exists (
			select from public.assignments a
			where a.submission = _submission and a.scholar = who
				and case _event
					when 'AssignmentApproved' then a.approved
					when 'AssignmentRemoved' then not a.approved
					when 'WorkCompensated' then a.completed
					else a.declined_at is not null
				end
				and public.can_approve_assignment(_submission, a.role)
		)) into _allowed
		from unnest(_scholars) who;
	elsif _event = 'SubmissionDone' then
		_allowed := _s.status = 'done' and _scholars <@ _s.authors and public._edits_submission(_submission);
	else
		raise exception 'The email % cannot be sent this way', _event using errcode = '22023';
	end if;
	if _allowed is not true then
		raise exception 'You cannot email these people about this submission' using errcode = '42501';
	end if;

	perform public._use_messages(
		_messages, array(select t.template from public.email_templates t where t.event = _event), (select auth.uid())
	);
	_sent := public.queue_email(_event, _args, _scholars, null, _s.venue, null);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.send_venue_email (text, text[], uuid[], uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.send_venue_email (text, text[], uuid[], uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.send_venue_email (text, text[], uuid[], uuid, jsonb) to authenticated;

-- remind_payer: email whoever was charged by a venue that the charge awaits them, which is all its
-- admins can do about one, since nobody else may approve spending someone's tokens.
create or replace function public.remind_payer (_transaction uuid, _messages jsonb default null) returns jsonb language plpgsql security definer
set
	search_path='' as $$
declare
	_t public.transactions;
	_sent jsonb;
begin
	select * into _t from public.transactions where id = _transaction;
	if _t.to_venue is null or _t.from_scholar is null or not public.isAdmin(_t.to_venue)
		or (_t.submission is not null and public.is_recused(_t.submission)) then
		raise exception 'You cannot send a reminder of this charge' using errcode = '42501';
	end if;
	if _t.status <> 'proposed' then
		raise exception 'This charge has already been answered' using errcode = 'RR086';
	end if;

	perform public._use_messages(_messages, array['SubmissionChargeNudge'], (select auth.uid()));
	_sent := public.queue_email(
		'SubmissionChargeNudge',
		array[
			_t.purpose,
			(select v.title from public.venues v where v.id = _t.to_venue),
			cardinality(_t.tokens)::text,
			_t.from_scholar::text
		],
		array[_t.from_scholar], null, _t.to_venue, null
	);
	perform public._use_messages(null, '{}', null);
	return _sent;
end;
$$;

alter function public.remind_payer (uuid, jsonb) OWNER to "postgres";

revoke
execute on function public.remind_payer (uuid, jsonb)
from
	public,
	anon,
	service_role;

grant
execute on function public.remind_payer (uuid, jsonb) to authenticated;

-- email_reaches: whether an email would reach anyone, so that whoever is about to send it isn't
-- shown one that won't go. People without a verified address get none, nor do those who silenced
-- it. It says only whether, not who or why, and only to those who could send it.
--
-- `_about` is the thank-you note, for those; the charge, for a reminder of one; what _notice_venue
-- takes, for an email about a role, a transaction or the venue; and otherwise the submission, with `_scholars` the people it would go to.
create or replace function public.email_reaches (
	_event text,
	_about uuid,
	_scholars uuid[] default null
) returns boolean language plpgsql security definer stable
set
	search_path='' as $$
declare
	_allowed boolean;
	_to uuid[] := _scholars;
begin
	if _event in ('ThanksReceived', 'ThanksShared', 'ThanksDeclined') then
		select
			public.isAdmin(t.venue) or public.isPriorityZero(t.venue),
			case when _event = 'ThanksReceived' then array(
				select a.scholar from public.assignments a
				where a.submission = t.submission and a.approved and a.scholar <> t.author
			) else array[t.author] end
		into _allowed, _to
		from public.thanks t where t.id = _about;
	elsif _event = 'SubmissionChargeNudge' then
		select public.isAdmin(t.to_venue), array[t.from_scholar] into _allowed, _to
		from public.transactions t where t.id = _about;
	elsif _event in (
		'AssignmentApproved', 'AssignmentRemoved', 'OfferDeclined', 'ClaimDeclined', 'WorkCompensated',
		'AssignmentClosedUnpaid', 'SubmissionDone', 'SubmissionRefunded'
	) then
		select public._edits_submission(_about) or exists (
			select from public.roles r where r.venueid = s.venue and public.can_approve_assignment(_about, r.id)
		) into _allowed
		from public.submissions s where s.id = _about;
	else
		_allowed := public._notice_venue(_event, _about, _scholars, false) is not null;
	end if;
	if _allowed is not true then
		raise exception 'You cannot send this email' using errcode = '42501';
	end if;
	return exists (
		select from public.scholars s
		where s.id = any(_to) and s.email is not null and public.notification_allowed(s.id, _event)
	);
end;
$$;

alter function public.email_reaches (text, uuid, uuid[]) OWNER to "postgres";

revoke
execute on function public.email_reaches (text, uuid, uuid[])
from
	public,
	anon,
	service_role;

grant
execute on function public.email_reaches (text, uuid, uuid[]) to authenticated;

--------------------------------------
-- Seed
insert into
	public.email_templates (event, template)
values
	(
		'AccessibleVersionAdded',
		'AccessibleVersionAdded'
	),
	(
		'AccessibleVersionRequested',
		'AccessibleVersionRequested'
	),
	('AssignmentApproved', 'AssignmentApproved'),
	(
		'AssignmentClosedUnpaid',
		'AssignmentClosedUnpaid'
	),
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
	(
		'CompensationRequestedToAdmins',
		'CompensationRequested'
	),
	(
		'CompensationRequestedToEditors',
		'CompensationRequested'
	),
	('ConflictDeclared', 'ConflictDeclared'),
	('DecisionChanged', 'DecisionChanged'),
	('DecisionCorrected', 'DecisionCorrected'),
	(
		'DecisionCorrectedByOther',
		'DecisionCorrectedByOther'
	),
	('DecisionRecommended', 'DecisionRecommended'),
	('DecisionReleased', 'DecisionReleased'),
	('DecisionToClose', 'DecisionToClose'),
	('DecisionToReviewer', 'DecisionToReviewer'),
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
	(
		'ReviewInvitationAccepted',
		'ReviewInvitationAccepted'
	),
	(
		'ReviewInvitationCancelled',
		'ReviewInvitationCancelled'
	),
	(
		'ReviewInvitationDeclined',
		'ReviewInvitationDeclined'
	),
	('ReviewInvited', 'ReviewInvited'),
	('ReviewInvitedByEmail', 'ReviewInvited'),
	('ReviewNotNeeded', 'ReviewNotNeeded'),
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewOverdue', 'ReviewOverdue'),
	(
		'ReviewOverdueToEditors',
		'ReviewOverdueToEditors'
	),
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
	(
		'SubmissionAssignedEditor',
		'SubmissionAssignedEditor'
	),
	('SubmissionCharged', 'SubmissionCharged'),
	('SubmissionChargeNudge', 'SubmissionChargeNudge'),
	('SubmissionClaimed', 'SubmissionClaimed'),
	('SubmissionDone', 'SubmissionDone'),
	(
		'SubmissionEditorConflicted',
		'SubmissionEditorConflicted'
	),
	('SubmissionHandedOff', 'SubmissionHandedOff'),
	('SubmissionIDChanged', 'SubmissionIDChanged'),
	('SubmissionNeedsEditor', 'SubmissionNeedsEditor'),
	('SubmissionRefunded', 'SubmissionRefunded'),
	('SubmissionsAssigned', 'SubmissionsAssigned'),
	(
		'SubmissionsAssignedEditor',
		'SubmissionsAssignedEditor'
	),
	(
		'SubmissionsNeedEditors',
		'SubmissionsNeedEditors'
	),
	('SubmissionsReady', 'SubmissionsReady'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('ThanksDeclined', 'ThanksDeclined'),
	('ThanksPendingReview', 'ThanksPendingReview'),
	('ThanksReceived', 'ThanksReceived'),
	('ThanksShared', 'ThanksShared'),
	('TokensMinted', 'TokensMinted'),
	('TokensReceived', 'TokensReceived'),
	('TransactionApproved', 'TransactionApproved'),
	(
		'TransactionDeclinedVenue',
		'TransactionDeclinedVenue'
	),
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
on conflict (event) do update
set
	template=excluded.template;

delete from public.email_templates
where
	event not in (
		'AccessibleVersionAdded',
		'AccessibleVersionRequested',
		'AssignmentApproved',
		'AssignmentClosedUnpaid',
		'AssignmentRemoved',
		'AuthorChangeApproved',
		'AuthorChangeDeclined',
		'AuthorChangeProposed',
		'AuthorChangeRequested',
		'AuthorDisowned',
		'AuthorInvited',
		'AuthorIsAssigned',
		'AuthorLinked',
		'AuthorListed',
		'AuthorRemoved',
		'CallForVolunteers',
		'ClaimDeclined',
		'CompensationChanged',
		'CompensationPending',
		'CompensationRequested',
		'CompensationRequestedToAdmins',
		'CompensationRequestedToEditors',
		'ConflictDeclared',
		'DecisionChanged',
		'DecisionCorrected',
		'DecisionCorrectedByOther',
		'DecisionRecommended',
		'DecisionReleased',
		'DecisionToClose',
		'DecisionToReviewer',
		'DiscussionOpened',
		'DueDateChanged',
		'ExtensionDeclined',
		'ExtensionRequested',
		'InviteAccepted',
		'InviteDeclined',
		'MessageAmongEditors',
		'MessageAmongReviewers',
		'MessageFromAuthors',
		'MessageFromReviewer',
		'MessageToAuthors',
		'MessageToReviewer',
		'NewFilesAllowed',
		'NewFileVersion',
		'NewOffer',
		'NewVolunteer',
		'OfferDeclined',
		'PaperRejected',
		'PaperRejectedByOther',
		'PaperReturned',
		'PaperSentBack',
		'RefundNeedsApproval',
		'RemovedFromPaper',
		'ReviewDueSoon',
		'ReviewerConflicted',
		'ReviewInvitationAccepted',
		'ReviewInvitationCancelled',
		'ReviewInvitationDeclined',
		'ReviewInvited',
		'ReviewInvitedByEmail',
		'ReviewNotNeeded',
		'ReviewOfferAccepted',
		'ReviewOverdue',
		'ReviewOverdueToEditors',
		'ReviewReminder',
		'ReviewReminderByEmail',
		'ReviewReturned',
		'ReviewRevised',
		'ReviewSubmitted',
		'ReviewWithheld',
		'RoleDeleted',
		'RoleEnrolled',
		'RoleInvite',
		'RolePriorityChanged',
		'RoleRemoved',
		'SubmissionAssignedEditor',
		'SubmissionCharged',
		'SubmissionChargeNudge',
		'SubmissionClaimed',
		'SubmissionDone',
		'SubmissionEditorConflicted',
		'SubmissionHandedOff',
		'SubmissionIDChanged',
		'SubmissionNeedsEditor',
		'SubmissionRefunded',
		'SubmissionsAssigned',
		'SubmissionsAssignedEditor',
		'SubmissionsNeedEditors',
		'SubmissionsReady',
		'SubmissionWithdrawn',
		'ThanksDeclined',
		'ThanksPendingReview',
		'ThanksReceived',
		'ThanksShared',
		'TokensMinted',
		'TokensReceived',
		'TransactionApproved',
		'TransactionDeclinedVenue',
		'UnmatchedNameJoined',
		'VenueAddressChanged',
		'VenueAdminAdded',
		'VenueAdminRemoved',
		'VenueDeactivated',
		'VenueOutOfTokens',
		'VenueReactivated',
		'VolunteerPaused',
		'VolunteerResumed',
		'WithdrawalClosed',
		'WithdrawalToClose',
		'WithdrawnAssignment',
		'WorkCompensated'
	);
