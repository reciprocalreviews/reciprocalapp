-- Tell people who are assigned where the manuscript is.
--
-- An assignment in RR only records work for compensation, but the mail announcing one linked
-- only to RR, and reviewers went looking here for a manuscript that is in the venue's own
-- reviewing system. send_email() now also passes the venue's reviewing system address and
-- whether it pays for reviewing, read from the venue's row, so the templates can say so and
-- link there. The `resend` function treats both as optional, so either can deploy first.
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
        'venue_payment_free', (select v.payment_free from public.venues v where v.id = new.venue)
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

alter function public.send_email () OWNER to "postgres";

-- `create or replace` re-opens EXECUTE through Supabase's default privileges.
revoke
execute on function public.send_email ()
from
	public,
	anon,
	authenticated;
