-- Notices that someone was assigned (AssignmentApproved, SubmissionsAssigned,
-- SubmissionsAssignedEditor) reply to whoever assigned them, resolved from the caller's own
-- verified address, instead of the venue's first admin. An assignee who can't find the
-- manuscript in the venue's reviewing system yet then reaches the editor who can fix it.
create or replace function public.queue_email (
	_event text,
	_args text[] default '{}',
	_scholars uuid[] default null,
	_proposal uuid default null,
	_venue uuid default null
) returns jsonb language plpgsql security definer
set
	"search_path" to 'public',
	'pg_temp' as $$
declare
	_caller uuid := (select auth.uid());
	_recipients jsonb := '[]'::jsonb;
	-- Notices that someone was assigned answer to whoever assigned them, usually an Associate
	-- Editor, not the venue's first admin: when an assignee can't find the manuscript in the
	-- venue's reviewing system yet, the person who can fix it is the one who assigned them.
	-- Resolved from the caller's own verified address, never from an argument, so no address
	-- crosses the API. Null when they have none, and resolve_venue_reply_to then gives the
	-- row the venue's address as before.
	_reply_to text := case
		when _event in ('AssignmentApproved', 'SubmissionsAssigned', 'SubmissionsAssignedEditor')
		then (select s.email from public.scholars s where s.id = _caller)
	end;
begin
	if _caller is null then
		raise exception 'Authentication required';
	end if;
	if _event is null or _event = '' then
		raise exception 'An event is required';
	end if;
	-- VerifyEmail is the one template that renders an ARGUMENT as a clickable link
	-- (templates.ts `urlArgs`), so allowing it here would let a caller send branded mail
	-- containing a link of their choosing. It is queued only by
	-- public.request_email_verification, which builds the URL itself.
	if _event = 'VerifyEmail' then
		raise exception 'VerifyEmail is queued only by request_email_verification';
	end if;

	-- Resolve scholar recipients. Scholars with no verified contact email are skipped:
	-- scholars.email holds only verified addresses, so a null here means "not verified".
	--
	-- Silenced scholars are skipped too. This is the whole of the opt-out mechanism: the
	-- registry used to say each producer was responsible for consulting
	-- public.notification_settings itself, and exactly one of them ever did, which is why the
	-- profile could only ever offer one checkbox. Resolving it here means marking a template
	-- `optional` is genuinely all it takes.
	--
	-- A template with no public.optional_emails row is consequential, matches nothing here,
	-- and always sends -- so a template missing from the seed fails toward delivering mail.
	if _scholars is not null then
		insert into public.emails (event, scholar, sender, venue, email, reply_to, subject, message, args)
		select _event, s.id, _caller, _venue, s.email, _reply_to, null, null, to_jsonb(_args)
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event);

		-- The same predicate, because this is what the caller is told it sent. Reporting the
		-- unfiltered list would have the application announce "emailed 4 people" for a notice
		-- that reached one, and those counts surface to users as feedback banners.
		select coalesce(jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email)), '[]'::jsonb)
		into _recipients
		from public.scholars s
		where s.id = any(_scholars) and s.email is not null
			and public.notification_allowed(s.id, _event);
	end if;

	-- Resolve a proposal's editor addresses.
	if _proposal is not null then
		insert into public.emails (event, scholar, sender, venue, email, subject, message, args)
		select _event, null, _caller, null, e, null, null, to_jsonb(_args)
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';

		select _recipients || coalesce(jsonb_agg(jsonb_build_object('name', e, 'email', e)), '[]'::jsonb)
		into _recipients
		from public.proposals p, unnest(p.editors) as e
		where p.id = _proposal and e is not null and e <> '';
	end if;

	return _recipients;
end;
$$;

alter function public.queue_email (text, text[], uuid[], uuid, uuid) OWNER to "postgres";

revoke
execute on function public.queue_email (text, text[], uuid[], uuid, uuid)
from
	public,
	anon;

grant
execute on function public.queue_email (text, text[], uuid[], uuid, uuid) to authenticated;

revoke
execute on function public.queue_email (text, text[], uuid[], uuid, uuid)
from
	service_role;
