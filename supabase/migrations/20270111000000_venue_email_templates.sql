-- A venue's own wording of the emails sent for it (#59, #295).

alter table public.emails
add column wording jsonb;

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

--------------------------------------
-- Security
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

-- use_venue_wording: give an email about a venue that venue's wording of it.
--
-- A trigger for the reason resolve_venue_reply_to is one: many functions queue mail, and one added
-- later should follow the venue's wording without having to know about it. The wording is copied
-- to the row, so the log still says what was sent after the venue changes it.
create or replace function public.use_venue_wording () returns trigger language plpgsql security definer
set
	search_path='' as $$
begin
	if new.venue is not null and new.wording is null and new.subject is null and new.message is null then
		select jsonb_build_object('subject', w.subject, 'body', w.body) into new.wording
		from public.email_templates t
		join public.venue_email_templates w on w.template = t.template
		where t.event = new.event and w.venueid = new.venue;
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
	('NewFilesAllowed', 'NewFilesAllowed'),
	('NewFileVersion', 'NewFileVersion'),
	('PaperRejected', 'PaperRejected'),
	('PaperRejectedByOther', 'PaperRejectedByOther'),
	('PaperReturned', 'PaperReturned'),
	('PaperSentBack', 'PaperSentBack'),
	('RefundNeedsApproval', 'RefundNeedsApproval'),
	('RemovedFromPaper', 'RemovedFromPaper'),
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
	('ReviewOfferAccepted', 'ReviewOfferAccepted'),
	('ReviewReminder', 'ReviewReminder'),
	('ReviewReminderByEmail', 'ReviewReminder'),
	('SubmissionWithdrawn', 'SubmissionWithdrawn'),
	('WithdrawalClosed', 'WithdrawalClosed'),
	('WithdrawalToClose', 'WithdrawalToClose'),
	('WithdrawnAssignment', 'WithdrawnAssignment')
on conflict (event) do update
set
	template=excluded.template;

delete from public.email_templates
where
	event not in (
		'AccessibleVersionAdded',
		'AccessibleVersionRequested',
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
		'NewFilesAllowed',
		'NewFileVersion',
		'PaperRejected',
		'PaperRejectedByOther',
		'PaperReturned',
		'PaperSentBack',
		'RefundNeedsApproval',
		'RemovedFromPaper',
		'ReviewerConflicted',
		'ReviewInvitationAccepted',
		'ReviewInvitationCancelled',
		'ReviewInvitationDeclined',
		'ReviewInvited',
		'ReviewInvitedByEmail',
		'ReviewOfferAccepted',
		'ReviewReminder',
		'ReviewReminderByEmail',
		'SubmissionWithdrawn',
		'WithdrawalClosed',
		'WithdrawalToClose',
		'WithdrawnAssignment'
	);

-- Calls the `resend` edge function, presenting one of the project's SECRET keys. It must
-- NOT use the publishable/anon key: that key is public (it ships in the browser bundle),
-- so authenticating with it would leave `resend` — which takes its recipient and template
-- arguments from the request — callable by anyone as an open relay for branded mail. The
-- function authorizes by comparing the presented key against the project's secret keys
-- (supabase/functions/_shared/auth.ts), which works for both a legacy `service_role` JWT
-- and a newer opaque `sb_secret_...` key. Hosted projects must have the `secret_key` and
-- `supabase_url` vault secrets set by hand; local dev seeds them from [db.vault] in
-- supabase/config.toml. There is no fallback to the older `service_role_key` secret name:
-- that transition finished, and the retired secret was dropped in 20260802000000.
create or replace function public.send_email () returns trigger language plpgsql security definer
set
	"search_path" to '' as $$
declare
  -- btrim so a secret pasted with a stray newline or space still works.
  _key text := btrim(coalesce(private.get_secret('secret_key'), ''));
  _url text := btrim(coalesce(private.get_secret('supabase_url'), ''));
  -- The application origin the rendered links should point at. Falls back to
  -- production, so an unconfigured project behaves as it did before.
  _origin text := public.site_origin();
  -- pg_net's handle on the request. Kept, where it used to be discarded: it is the only
  -- way to find the answer, which arrives asynchronously in net._http_response.
  _request_id bigint;
begin
  -- Delivery is still BEST EFFORT. The row in public.emails is the durable record that a
  -- message was meant to go out; whether the edge function can be reached is a deployment
  -- concern and must never roll back the caller's transaction. What changes here is that
  -- "best effort" stops meaning "unrecorded": both failure paths below now write a
  -- terminal delivery state, so the row says what happened instead of only leaving a
  -- warning in a log nobody reads.
  --
  -- The state is recorded with an UPDATE against the row we were just handed, not by
  -- assigning to NEW: this is an AFTER trigger, so the row is already written and NEW is a
  -- copy. That UPDATE is allowed despite the "emails can't be edited" policy (using(false))
  -- because this function is SECURITY DEFINER owned by postgres, which owns the table, and
  -- the table does not FORCE row level security -- so policies do not apply to it. The
  -- policy still binds `authenticated`, which is who it was written for.
  --
  -- AFTER rather than BEFORE, deliberately. A BEFORE INSERT trigger runs before the table's
  -- CHECK constraints and foreign keys (emails_cc_shape, emails_scholar_fkey, ...), so
  -- moving this earlier to make NEW writable would post the message to Resend and only then
  -- discover that the row it was sending is about to be rejected: mail sent on behalf of a
  -- row that never existed. One extra UPDATE is the cheaper half of that trade.
  if _key = '' or _url = '' then
    raise warning 'send_email: % is not configured, so email % was recorded but not delivered',
      case when _url = '' then 'the supabase_url vault secret' else 'the secret_key vault secret' end,
      new.id;
    update public.emails
    set delivery = 'failed',
        delivery_detail = 'not posted: the '
          || case when _url = '' then 'supabase_url' else 'secret_key' end
          || ' vault secret is not configured',
        delivery_at = now()
    where id = new.id;
    return new;
  end if;
  begin
    -- Post to the Resend edge function. If the supabase URL is set to localhost, replace it with host.docker.internal so we hit the host machine, not the container.
    -- The key goes on `apikey`: `Authorization: Bearer` is reserved for JWTs, and the newer
    -- opaque `sb_secret_...` keys are rejected there.
    select net.http_post(
      url:=replace(_url, '127.0.0.1', 'host.docker.internal') || '/functions/v1/resend',
      headers:=jsonb_build_object(
          'Content-Type', 'application/json',
          'apikey', _key
      )::jsonb,
      body:=jsonb_build_object(
        'to', new.email,
        -- to_jsonb of a null array yields JSON null, which the edge function's `.nullish()`
        -- schema accepts, so a message with no Cc is indistinguishable from one sent before
        -- the column existed.
        'cc', to_jsonb(new.cc),
        -- Null means "the stewards", which the edge function substitutes. Only SECURITY
        -- DEFINER functions can set it -- the table's INSERT privilege is revoked from
        -- authenticated and anon -- which is the same property that keeps `to` safe.
        'reply_to', new.reply_to,
        'subject', new.subject,
        'message', new.message,
        'event', new.event,
        'args', new.args,
        'origin', _origin,
        -- Who the message is to, so an optional notice's footer can link to the recipient's
        -- own notification settings (settingsUrlFor in _shared/templates.ts). Null for mail
        -- with no scholar, such as the steward inbox, which then gets no such link.
        'scholar', new.scholar,
        -- The venue the message is about, so the footer can name it and send questions about
        -- it to its editors rather than the stewards. Its short name where it has one, as the
        -- venue bar shows it (venueBarName). Both null for mail that is not about a venue,
        -- which keeps the steward footer.
        'venue_title', (select coalesce(nullif(btrim(v.short_title), ''), v.title) from public.venues v where v.id = new.venue),
        'venue_path', (select coalesce(v.slug, v.id::text) from public.venues v where v.id = new.venue),
        -- Where the venue's reviewing happens, for the notices that tell someone assigned that
        -- the manuscript is there and not here, and whether it pays for the work at all. Read
        -- here, not passed as arguments, so no caller can choose a link in branded mail.
        'venue_review_system_url', (select v.review_system_url from public.venues v where v.id = new.venue),
        'venue_payment_free', (select v.payment_free from public.venues v where v.id = new.venue),
        -- Its own wording of this email, if it has one (use_venue_wording).
        'wording', new.wording
      )
    ) into _request_id;

    -- 'queued' is an honest non-answer, not a success. net.http_post returns the instant it
    -- has written a row to net.http_request_queue; nothing has been delivered yet and
    -- nothing may ever be. public.reconcile_email_delivery() turns this into a verdict.
    update public.emails
    set request_id = _request_id,
        delivery = 'queued',
        delivery_at = now()
    where id = new.id;
  exception when others then
    -- pg_net validates the URL synchronously, so a malformed value raises here rather than
    -- in the background worker. Warn, record it as terminal, and carry on.
    raise warning 'send_email: email % was recorded but could not be queued for delivery: % (%)',
      new.id, sqlerrm, sqlstate;
    update public.emails
    set delivery = 'failed',
        delivery_detail = 'not posted: ' || sqlerrm || ' (' || sqlstate || ')',
        delivery_at = now()
    where id = new.id;
  end;
  return new;
end;
$$;

create or replace trigger venue_email_templates_audit
after insert or update or delete on public.venue_email_templates for each row
execute function public.log_audit_event ();
