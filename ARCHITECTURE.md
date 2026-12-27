# Architecture

_Last revised: 2026-09-13_

This document describes the implementation of the Reciprocal Reviews platform — what runs where, how requests flow, and the conventions contributors should follow when extending it. For the user-facing design and rationale, see [DESIGN.md](DESIGN.md). The two documents are intended to stay in sync; changes to either should be audited against the other.

## Stack

Production runtime dependencies are deliberately small. Only three libraries ship to the browser:

- `@supabase/ssr` and `@supabase/supabase-js` — Supabase client (auth, Postgres, Realtime)
- `marked` — Markdown rendering for rich text fields

Everything else is build- or test-time tooling. The full set:

| Concern                  | Tool                                                                                              |
| ------------------------ | ------------------------------------------------------------------------------------------------- |
| Frontend framework       | Svelte 5 (runes) + SvelteKit 3                                                                    |
| Language                 | TypeScript 7 (strict); `svelte-check` reads `.svelte` files through `@sveltejs/ts-content-mapper` |
| Hosting                  | Vercel via `@sveltejs/adapter-vercel`                                                             |
| Database, auth, realtime | Supabase (Postgres + GoTrue + Realtime)                                                           |
| Edge functions           | Supabase Functions (Deno)                                                                         |
| Outbound email           | Resend, fronted by an Edge Function                                                               |
| Unit tests               | Vitest (`src/**/*.unit.ts`)                                                                       |
| Integration tests        | Playwright, Chromium only (`end2end/`)                                                            |
| Locale validation        | `ts-json-schema-generator` + `ajv`                                                                |
| Build runtime            | Node ≥ 22                                                                                         |
| Code style               | Prettier (tabs, single quotes, 100-char lines)                                                    |

## Request flow

A typical authenticated request:

```
Browser
  │  cookies (Supabase session)
  ▼
Vercel runtime
  │  hooks.server.ts → createServerClient → getClaims (validate JWT)
  ▼
SvelteKit route (+page.ts / +page.svelte / +server.ts)
  │  getDB() → SupabaseCRUD methods
  ▼
Supabase Postgres (RLS-enforced)
  │
  ├──► Postgres Changes ──► RealtimeChannel ──► invalidateAll()
  │                                              (on subscribed clients)
  │
  └──► (writes to `emails` table) ──► resend / remind Edge Functions ──► Resend API
```

The Vercel function is pinned to **`sfo1`** ([vite.config.ts](vite.config.ts), the `adapter` option of `sveltekit()`), because the Supabase project is in **AWS `us-west-1`**. They are a pair: the function defaulted to `iad1`, which made every server-side query a cross-country round trip of roughly 130ms, and a load that runs two of them serially paid it twice. Moving either side without the other reintroduces that. `regions` belongs in the adapter options rather than [vercel.json](vercel.json) — the adapter writes it into the function's `.vc-config.json`, which is what the Build Output API actually reads.

Reads are gated by Postgres row-level security, so the database is the last line of defense regardless of what the client requests. Writes that should produce email enqueue rows in the `emails` table; an Edge Function consumes them and posts to Resend in production (or logs to the console in local dev).

### Shared and private responses

Four routes — `/`, `/[[lang]]/terms`, `/[[lang]]/updates`, `/[[lang]]/help` — render the
same HTML for every anonymous visitor, and are listed in `PUBLICLY_CACHEABLE` in
[hooks.server.ts](src/hooks.server.ts). For a request carrying no Supabase session cookie
they are returned `public, max-age=0, s-maxage=3600, stale-while-revalidate=86400` with
`Vary: cookie`, so Vercel's CDN serves them without invoking the function; for a request
carrying one they are returned `private, no-store` and rendered for real.

They used to be `prerender = true` instead. That was free, but it ran
[+layout.server.ts](src/routes/+layout.server.ts) at build time against a request with no
cookies, so `cookies: []` was baked into the shipped payload and a signed-in scholar
landed on the anonymous header until hydration replaced it. Per-request rendering plus
per-request caching keeps the anonymous path off the function while giving a signed-in
scholar a correct header in the first byte.

Four details hold it together, and none of them is optional:

- **The decision lives in the hook, not in a `load` calling `setHeaders`.** Kit applies
  `setHeaders` values and _then_ `Set-Cookie` inside the `resolve()` that `handle` awaits,
  so a load cannot see a cookie it is about to set and the hook can. A response that sets
  any cookie is therefore never marked public — the interlock against caching a session.
- **`Vary: cookie`, on both branches.** A request bearing cookies can never match the
  entry cached for requests bearing none.
- **`max-age=0` beside `s-maxage`.** The shared cache may keep the anonymous copy; the
  browser may not, or a visitor who signs in would be served it from their own disk cache,
  where no request happens and nothing can correct it.
- **Matching on `event.route.id`, not the pathname.** `[[lang]]` is optional and
  unconstrained, so `/terms`, `/en/terms` and `/anything/terms` all resolve to
  `/[[lang]]/terms`.

Why this matters beyond the four routes: `+layout.server.ts` serializes the session
cookies, JWT included, into the HTML and into every `__data.json`. Anything that becomes
publicly cacheable while carrying that payload hands one scholar's session to whoever asks
next. **Adding a route to `PUBLICLY_CACHEABLE` is a claim that its output is identical for
every anonymous visitor** — and adding anything personalized to a route already on the
list breaks that claim silently.

## Source tree

```
src/
  app.html, app.d.ts        SvelteKit shell and app-wide types
  hooks.server.ts           Per-request Supabase server client + auth gating
  routes/[[lang]]/          Pages and endpoints; [[lang]] is an optional locale prefix
  lib/
    auth/                   Authentication abstraction
    components/             Shared design-system components (Button, Card, Form, ...)
    data/                   CRUD interface + Supabase implementation, realtime helper
    locales/                LocaleText type, Text component, generated JSON schema
    validation.ts           Shared input validators
  data/
    database.ts             Generated Supabase types (do not edit)
    types.ts                Hand-rolled domain types
  email/
    templates.ts            Email template registry
static/
  locales/en.json           Localized strings (validated against LocaleText.json)
  brand/                    Logo, favicons, and social card; see its README
  robots.txt                Crawl policy; points at the generated /sitemap.xml
supabase/
  schemas/                  Authoritative declarative table schemas (one file per table)
  migrations/               Timestamped migration history
  functions/                Edge functions (Deno)
  dr/                       Disaster recovery: dump.sh, manifest.sql
  config.toml               Local Supabase config
end2end/                    Playwright integration tests
scripts/
  updates.js                Generates updates.json from CHANGELOG.md at build time
  icons.js                  Rasterizes static/brand/logo.svg into its PNG derivatives
```

## Authentication

Auth is **ORCID**, via Supabase's custom OIDC provider ([#19](https://github.com/reciprocalreviews/reciprocalapp/issues/19)) — the exclusive, mandatory sign-in. The integration is centralized so route code never touches Supabase Auth directly.

- [src/routes/[[lang]]/login/+page.svelte](src/routes/[[lang]]/login/+page.svelte) offers a single "Sign in with ORCID" button. `SupabaseAuth.signInWithORCID()` ([src/routes/Auth.svelte.ts](src/routes/Auth.svelte.ts)) calls `signInWithOAuth({ provider: 'custom:orcid', scopes: 'openid' })`; ORCID returns to [src/routes/auth/callback/+server.ts](src/routes/auth/callback/+server.ts), which does the PKCE `exchangeCodeForSession` and lands the scholar at `/scholar/[id]`. A failed exchange returns to `/login?error=orcid`, which the login page surfaces rather than failing silently.
- **Returning somewhere after sign-in.** `/login?next=/some/path` lands the scholar at that path instead of their profile; it is how the notification-settings link in an optional email's footer reaches `/scholar/[id]#notifications-…`, since those controls only render on the reader's own profile while signed in, and how every email button reaches its page (see Email). Inside the app, [loginHref](src/lib/auth/next.ts) builds the same link back to the current page for the header's "Log in", for every `[Log in](/login)` in the locale file ([Text.svelte](src/lib/locales/Text.svelte) rewrites `href="/login"` in rendered markdown, so the strings stay location-free), and for the stale-cookie redirect in `+layout.ts`. The `SIGNED_OUT` listener in `+layout.svelte` deliberately stays plain `/login`: it also fires on a voluntary sign-out, and returning the next person to sign in on that browser to the last one's page would be wrong. A reader who is already signed in never sees the login page: [login/+page.ts](src/routes/[[lang]]/login/+page.ts) redirects in the load to `next`, or to their profile. [safeNext](src/lib/auth/next.ts) accepts only a path on this site (a single leading `/`, no whitespace or control characters, same origin after parsing) and drops anything else, so the parameter cannot become an open redirect. ORCID returns to `/auth/callback` rather than to `/login`, and its redirect URL is in the provider's allow-list, so `next` crosses that round trip in a ten-minute cookie (`rr_next`, path `/auth/callback`) that the callback reads, re-validates and clears. [Scholar.svelte](src/routes/[[lang]]/scholar/[id]/Scholar.svelte) scrolls to a `#notifications-…` fragment once the section renders, because it renders after the browser's own jump to the fragment has already found nothing.
- **The provider identifier must carry the `custom:` prefix.** Supabase requires it for custom OAuth/OIDC providers; a bare `'orcid'` is rejected at `/auth/v1/authorize`. Do not cast the value — `Provider` already admits `` `custom:${string}` ``, so a wrong slug is caught by `npm run check:now` instead of failing only in a hosted environment, which is how the wrong value survived review once already.
- The provider is configured in the hosted Supabase Dashboard (Authentication → Providers → New Provider → **Auto-discovery (OIDC)**), with the bare issuer URL `https://orcid.org` (staging: `https://sandbox.orcid.org`), scope `openid`, and **`email_optional = true`** — ORCID releases no email on any membership tier, and without that flag GoTrue refuses to create the user. Custom OIDC cannot be expressed in `config.toml`, so local dev and CI use a password grant instead.
- On first sign-in the `handle_new_scholar` trigger creates the scholar row from the OIDC metadata (`orcid`/`name`); it does **not** set an email (ORCID does not release one).
- [src/hooks.server.ts](src/hooks.server.ts) creates a per-request Supabase server client from cookies and exposes it on `event.locals.supabase`. The JWT is validated locally via `getClaims()` in [src/routes/+layout.ts](src/routes/+layout.ts) before scholar data is loaded.
- [src/lib/auth/Authentication.ts](src/lib/auth/Authentication.ts) and `src/routes/Auth.svelte` wrap session state for client code. Routes consume auth via `getAuth()`.
- **Expired-session handling.** When a session dies (token expiry, a revoked refresh token, or a local DB reset), the scholar is sent to `/login` instead of being left on an authenticated page where every write fails with a cryptic RLS/permission error. Two hooks cover it, gated by [`requiresAuth()`](src/lib/auth/requiresAuth.ts) (public routes — landing, login, about, help, contact, brand, terms, updates, verify — are exempt; every page the footer links to belongs on that list, since a broken session is exactly when someone reaches for them): the layout load ([+layout.ts](src/routes/+layout.ts)) redirects when an auth cookie is present but `getClaims()` yields no user (a present-but-invalid session — distinct from an anonymous visitor, who has no cookie and is not redirected); and the `onAuthStateChange` listener in [+layout.svelte](src/routes/+layout.svelte) redirects on a live `SIGNED_OUT` event.

**Contact email + verification (app-level, #27).** Because ORCID carries no email, a scholar's contact email is collected separately and its ownership verified in-app — independent of Supabase auth. `scholars.email` holds only a **verified** address (or null). Two things enforce that, and both are needed: it is written solely by the `verify_email` RPC, and the column privilege to write it is revoked (see Column privileges below).

A logged-in scholar with no verified email sees a persistent banner ([Banners.svelte](src/lib/components/Banners.svelte)) and receives no notifications. Requesting or changing an email (`requestEmailVerification` in [SupabaseCRUD](src/lib/data/SupabaseCRUD.svelte.ts)) calls the `request_email_verification` RPC, which does everything inside the database: it stores a pending candidate and a sha256 token hash in `email_verifications` (deny-all RLS, **24-hour** expiry, one active request per scholar, one-minute cooldown), builds the link from the `site_url` vault secret, and queues the branded email itself, recording which `emails` row carried the link in `email_id`.

**The window is 24 hours, not fifteen minutes, because the clock starts at the wrong end** ([#164](https://github.com/reciprocalreviews/reciprocalapp/issues/164)). `expires_at` is set when the row is written, but between that instant and a readable message sit a best-effort `net.http_post`, an edge function cold start, Resend's queue, and the recipient's mail server — university greylisting alone routinely adds five to fifteen minutes. A quarter-hour budget could be spent before the link was reachable. The blast radius argues the same way: a 256-bit token that never appears on screen and grants only "set my contact address" is not a password reset.

**The RPC returns nothing.** The raw token never reaches the client, and the caller supplies neither the message body nor the link's origin. Each of those is load-bearing: returning the token let anyone read it from the network tab and confirm an address they did not control; a caller-supplied body plus a caller-chosen recipient is an open relay; and a caller-supplied origin would put a link to a host of their choosing inside genuinely branded mail. The queued row is written with a **null `scholar` and `sender`** so that no branch of the `emails` SELECT policy matches it — otherwise the requester could read the token straight back out of the row.

The anon-callable `verify_email` RPC ([src/routes/[[lang]]/verify/[token]/+page.server.ts](src/routes/[[lang]]/verify/[token]/+page.server.ts)) validates the token and commits the candidate into `scholars.email`. It deliberately does **not** delete the request: verification is idempotent within the 24-hour window, so an email security scanner or a link prefetch cannot burn the link before the scholar clicks it.

**Nor does it delete on expiry any more, which is what makes a resend possible** ([#164](https://github.com/reciprocalreviews/reciprocalapp/issues/164)). Deleting the lapsed row threw away the only record that a scholar had ever asked for anything — and with `email_verifications` under deny-all RLS and no read RPC, the application had no memory of a pending verification at all. A scholar who missed the window came back to an empty form, with no sign of which address was waiting and no way to ask for another; the expired page could only tell them to "request a new one from your profile". The row now survives both endings, so `verified_at` rather than the row's existence is what answers "is something pending?", and a confirmed request is checked **before** the clock — otherwise reopening a two-day-old message would report an expiry for an address that is already theirs. Retention is bounded by construction: `scholar` is the primary key, so a later request replaces the row rather than adding to it, and the table cannot grow past the number of scholars.

`pending_email_verification` is the read half, and the reason the row is kept. It answers for `auth.uid()`, takes no argument, and returns the caller's candidate address, its timestamps, whether it has lapsed, the instant the cooldown lifts, and the coarse delivery status of its message — and **nothing else**. Three omissions are deliberate and asserted in [email_verifications_rls.sql](supabase/tests/rls/email_verifications_rls.sql), which pins the whole key set rather than three absences: the token hash (the secret the design exists to keep inside the database), `email_id` (it names a row whose `args` carry the raw link), and `delivery_detail` (edge-function diagnostics that can quote a payload). The cooldown comes back as an **instant** rather than a duration so the interface counts down to the moment the RPC starts accepting again, instead of re-deriving "one minute" in the browser and disagreeing with the database by a second — the difference between a button that works when it lights up and one that answers with an error. [VerifyEmail.svelte](src/lib/components/VerifyEmail.svelte) renders it on the profile and on the expired-link page; on the latter the RPC's own `42501` **is** the signed-out test, since `EXECUTE` is revoked from `anon`, so no session check has to be plumbed into a route that is deliberately exempt from the auth redirect.

Erasure has to reach these messages specially. The `VerifyEmail` row is attributed to nobody, so the redaction pass keyed on `scholar`/`sender` never matched it, and an erased scholar's unverified candidate address and raw verification URL survived indefinitely; `forget_scholar` now redacts by `email_id` before deleting the request.

**Column privileges on `scholars`.** The update policy authorizes the row but says nothing about columns, and `grant all` gave `authenticated` a table-wide UPDATE — so a scholar could set `steward = true` on themselves, rewrite `orcid` to claim another researcher's identity, or set `email` directly and skip verification entirely. Because a column-level revoke is a no-op while the table-level privilege stands (as in [20260601000000_rls_corrections.sql](supabase/migrations/20260601000000_rls_corrections.sql)), the table UPDATE is revoked and only `name`, `available`, `status`, `status_time` are re-granted. `email` is written by `verify_email` and `status_reminder_time` by the remind function, both of which bypass these grants. Covered by [scholars_columns_rls.sql](supabase/tests/rls/scholars_columns_rls.sql) — the pre-existing row-level tests all passed while this was open.

That narrowing left `steward` writable by nobody, which was correct and also meant stewardship could only be conferred at a psql prompt. The tool that migration deferred — "a `SECURITY DEFINER` RPC gated on `isSteward()`, not a blanket table privilege" — is [set_steward](supabase/migrations/20260818000000_set_steward.sql), and the column grants are deliberately untouched, because they are what makes it the only path. Two guards protect the floor: nobody may demote themselves, so stepping down is always an act another steward performs; and the last steward may not be demoted at all. The second looks unreachable and is not — serially it is, since demoting X requires a steward caller other than X, so one always survives. It earns its place concurrently, and only alongside the row lock the function takes before deciding anything: under `READ COMMITTED` two stewards demoting each other would each see the other still standing, and both would succeed. Covered by [set_steward_rpc.sql](supabase/tests/rpc/set_steward_rpc.sql), which also re-asserts that the column grant is still narrow — if that ever passes, every guard above can be walked around.

## Data access

All database I/O — both the write path and the page-load read path — goes through an abstract interface, not the Supabase client directly. This keeps route code free of database-specific concerns and makes the backend swappable or mockable.

- The interface is [src/lib/data/CRUD.ts](src/lib/data/CRUD.ts).
- The Supabase implementation is [src/lib/data/SupabaseCRUD.svelte.ts](src/lib/data/SupabaseCRUD.svelte.ts). The root [src/routes/+layout.ts](src/routes/+layout.ts) builds a single instance, returns it as the `db` load datum, and the root `+layout.svelte` exposes that same instance via `setDB()` / `getDB()`.
- **Writes** return `Result<T> = { data?: T; error?: DBError; notified?: Notification[] }`. The `handle()` helper in `src/routes/feedback.svelte.ts` wraps calls and posts errors to the global feedback bus, so component code is typically `await handle(db().someMethod(...))`.
- **A batch of notifications becomes one banner.** Each `Notification` may carry a `group` key, and [notifications.ts](src/lib/data/notifications.ts) collapses a group of more than `GROUP_MAX` (3) into a single banner naming its first entry and counting the rest — the same rule DESIGN.md already applies to mail, where a bulk import sends one message rather than one per row. It exists because `handle()` posted one banner per entry into a stack with no cap and no auto-dismiss, inside the sticky header: a call for volunteers to a three-hundred-volunteer role produced three hundred bars, pushed `main` below all of them, inflated the `--nav-height` that `Page.svelte` and `scroll-padding-block-start` depend on, and covered the nav controls — a hazard that still applies to every banner in this stack, though no longer to the beta notice, which moved to the footer in #176 precisely because it was charging that stack a permanent band — which is why three e2e tests still drain the stack by hand before clicking logout. The key is the email template name, set in `queueEmail`, so `inviteToRole`'s loop of single-recipient sends collapses as one batch even though each send resolves separately. Collapsing never yields zero banners: only two of the app's ~76 `handle()` call sites pass a success string, so for the rest these notifications are the only evidence the action did anything. The count matters as much as the name — `queue_email` skips scholars with no verified address and anyone who opted out, so who was emailed is not who was asked, and the number is how that difference stays visible. The collapsed wording is written by the **producer**, not assembled by the feedback layer: a plural is not a suffix — "was emailed" has to become "were emailed" — and the producer is also the only place with locale. It travels on the notification as `collapsed`, still carrying its `{count}` placeholder, because the batch size is not knowable where it is built (`inviteToRole` reaches `queueEmail` once per invitee, each call seeing one recipient); the feedback layer fills the count once it has seen the whole batch. A group whose producer supplied no plural still collapses, falling back to appending a count to the singular — worse prose, but it never shows one message speaking silently for three hundred people. The rules are a pure function so they can be tested without a component or a stubbed `$app/navigation`.
- **List reads that can pass 1000 rows page.** PostgREST caps a response at `max_rows` (1000) without an error, so a venue roster read in one request silently dropped everyone past the thousandth volunteer. `allRows()` in `SupabaseCRUD` pages with `.order('id').range()` until a short page; the venue roster reads (`getVenueCommitments`, `getVenueVolunteers`, `getVenueSettingsVolunteers`) use it, as `getVenueSubmissionIdentities` already did by hand. `getVenueSubmissions`, `getVenueAssignments` and `getVenueSubmissionEditors` do too. The loop itself is [supabase/functions/\_shared/allRows.ts](supabase/functions/_shared/allRows.ts), shared with the `remind` function, whose venue-wide reads page for the same reason: it infers a missing editor from absent rows, so a truncated read mailed editors about submissions that had one. `getVenueSubmissions` filters by status: the submissions page loads only active submissions, or only done ones under `?done`, so the active list and every read keyed on it stay the size of the venue's current work. Passing `null` reads both, which the page's load does when the `?search` flag, a `?filter=` link or an unmatched `?close=` makes it a search.
- **Counts are GETs, never `head: true`.** PostgREST can drop a kept-alive connection after answering a `HEAD`, and the gateway's next request on it then fails. The gateway repeats a `GET` but not a `POST`, so an unrelated `rpc` read came back 502 and the submissions page said it could not load. Count with `{ count: 'exact' }` and `.limit(0)`, as `count()` in `SupabaseCRUD` expects.
- **Page loads send their reads in rounds.** Each round holds the reads that need only what earlier rounds returned, sent together with `Promise.all`; reads awaited one after another cost a round trip each, which on a slow connection made the submission page take ten seconds. `getScholar` shares one request among simultaneous lookups of the same scholar, and lists pass names they already loaded to `ScholarLink` rather than having each link look its scholar up.
- **Reads used by load functions** return `ReadResult<T> = { data: T; error?: DBError }` — `data` is always present (null on a missing row or a failed query) so loads can destructure `data` with the same nullability the raw query builder gave them. Read failures are logged by the implementation, not surfaced. Load functions obtain the instance via `const { db } = await parent()` and call `db.getX(...)`; they never touch the query builder ([#137](https://github.com/reciprocalreviews/reciprocalapp/issues/137)).
- The raw Supabase client is **not** returned as load data. It is reachable only through `db.client`, the single sanctioned escape hatch, used only by auth (`+layout.svelte`, `getClaims()`) and realtime ([src/lib/data/SupabaseRealtime.ts](src/lib/data/SupabaseRealtime.ts)).

New domain operations should be added as methods on the `CRUD` interface and implemented on `SupabaseCRUD`, never as ad-hoc Supabase calls in a route.

**Two reads that look like one question are two.** The scholar profile's Tasks table is `scholar_tasks()`, and the approver rows below it come from `scholar_approver_roles()` ([20260920000000](supabase/migrations/20260920000000_editor_tasks_when_actionable.sql)). They were one: the load fetched every open assignment, rendered that array as the task list, and mapped the _same_ array to role ids to find what the scholar approves on. Narrowing what the table displayed therefore silently deleted the approver's "pending assignment" and "compensation to approve" rows — a coupling nothing in either call site announced. They are separate functions now, and `scholar_approver_roles` deliberately keeps the _old_, wider filter so that narrowing the task list cannot reach it. Both answer for `auth.uid()` rather than taking a scholar id, because the table is drawn only on your own profile, and so does the profile's list of submissions (`my_submissions`, see Authorship privacy), which nobody else may see; the profile load gates them on the signed-in user, which it reads from the root layout's `claims.sub` and **not** from `scholar`, a key this route's own `+layout.ts` shadows with the _viewed_ scholar's row.

**A filter built by hand must quote its values.** Most reads use the query builder's own `eq` and `in`, which encode their arguments. Two do not, because matching one typed string against two columns in a single round trip means composing an `or()` filter — and `or()` takes a string, so its values are concatenated in: `findScholarsByAddresses` and `findScholar`. Values interpolated into one go through [postgrestFilter.ts](src/lib/data/postgrestFilter.ts), which always double-quotes and backslash-escapes `"` and `\`. That is deliberately stricter than supabase-js's own `in()`, which quotes only when a value contains `,`, `(`, or `)` and escapes nothing at all — so it is not the reference implementation to copy. The escaping is not hypothetical: `validEmail` permits a quote in a local part, so `a"b@c.co` is an address the role-invite field accepts, and wrapped in bare quotes it closes the value early and the remainder is read as filter syntax.

Relatedly, every scholar query names its columns rather than using a bare `select()`. The `scholars` SELECT policy is `using (true)`, so a wildcard hands out every column of any row a caller can name — including contact addresses to anyone who can type into a name field.

**A field of several searches caches its answers by query text, not by position.** `ScholarSearch` asks one question over and over, so it carries a sequence number: a slow earlier answer really can overwrite a later one. The role invite asks several questions at once and keys its answers by the exact query string, so editing the first query leaves the second one's answer alone and a late answer lands under the question it was about. That removes staleness handling entirely; the only guard left is a teardown flag. It also decides how the queries are sent: addresses and ORCID iDs go in one batched `findScholarsByAddresses`, but names go one `findScholarsByName` each, because `scholarsByNameQuery`'s `limit(3)` is per query and PostgREST cannot express a per-branch limit inside an `or()` — merged, three matches for the first name would leave nothing for the rest. If that burst ever matters, the escape hatch is a `find_scholars_by_names(text[])` RPC with a `lateral` join and a per-name limit.

### Atomic operations

Operations that perform more than one write — minting or moving tokens, recording a payment alongside the tokens it moves, provisioning a venue — run as `SECURITY DEFINER` Postgres RPCs so each completes in a single transaction; a connectivity loss can no longer leave partial state (tokens moved with no transaction recorded, a submission with orphaned proposed payments, a half-provisioned venue). The CRUD method resolves/validates inputs (reads), calls the RPC for the atomic write, and surfaces the result. Because `SECURITY DEFINER` bypasses RLS, each RPC re-implements its tables' authorization and anti-self-dealing rules in its own body.

The atomic RPCs are `mint_tokens`, `transfer_tokens`, `approve_transaction`, `create_submission`, `create_volunteer` / `accept_role_invite` (volunteer record, its answers to the role's questions, and its welcome grant), and `approve_venue_proposal` ([#136](https://github.com/reciprocalreviews/reciprocalapp/issues/136)), alongside the pre-existing `complete_assignment`, `mark_submission_done` (and `close_submission`, which composes it with `complete_assignment`), `bulk_import_submissions`, and the submissions list's bulk actions (`close_submissions`, `set_submissions_open_to_volunteers`, `delete_submissions`; see [Submission completion](#submission-completion)). `request_compensation`, `match_assignments` ([20261004010000](supabase/migrations/20261004010000_unmatched_assignments_and_claims.sql)) and `assign_submissions` ([20261115010000](supabase/migrations/20261115010000_assign_submissions.sql)) are definer RPCs for a different reason: their callers cannot see the rows they need to read (see [Claims and unmatched assignments](#claims-and-unmatched-assignments)). Each is defined in a migration and mirrored into the relevant `supabase/schemas/` file so it sits next to the table it operates on. `bulk_import_submissions` admits a venue's admins and its priority-0 editors (`isAdmin` or `isPriorityZero`, so a paused editor still counts), and the INSERT policy on imported rows applies the same test; the mint it sizes is still only proposed. `remove_volunteer` admits `isAdmin` or `isPriorityZero`, since the volunteers UPDATE policy admits only the volunteer themselves. It sets `active = false` on another scholar's accepted record and queues a consequential `RoleRemoved` email. The client then sends the opt-in `VolunteerPaused` notice, as a pause does. `create_volunteer` admits putting someone else in a role through `can_staff_role(_role)`, which is true for `isAdmin`, `isPriorityZero`, or an accepted, active holder of the role's `approver` role; the volunteers INSERT policy uses the same test, and [canStaffRole.ts](src/lib/data/canStaffRole.ts) mirrors it to decide where the invite form appears. With `_accepted` it seats them directly and queues the consequential `RoleEnrolled` email ([20261102000000](supabase/migrations/20261102000000_unmatched_name_joined.sql)).

**Every path that moves existing value goes through one function**, [`public._move_tokens`](supabase/schemas/tokens.sql) ([20260830000000](supabase/migrations/20260830000000_token_scaling_phase1.sql)). Six RPCs used to pick tokens with `select id from tokens where <holder> order by id limit N` and then move them with `update ... where id = any(_token_ids)` — no lock on the select, and no ownership predicate on the update. Under `READ COMMITTED` two concurrent draws on the same holder see the same snapshot and, because the order was `id` and therefore deterministic, select **the same rows**; the second update blocks on the first's row locks and then, since `id = any(...)` is still true once the first commits, overwrites them. Both callers report success and both write a `transactions` row, but the first recipient's tokens are gone. The holder's `count(*)` stays consistent, which is why nothing noticed — only `reconcile_ledger`'s conservation check would have caught it, a day later. Reproduced before the fix with a 50-token reserve and two sessions each drawing 25: both reported moving 25, and the first scholar ended up holding 0. It also owns the one case where value is _created_ rather than moved: `_mint_shortfall` mints what a reserve cannot cover, and since [20260902000000](supabase/migrations/20260902000000_shortfall_mints_are_recorded.sql) it takes `_mint_creator` and `_mint_purpose` and **refuses to mint without them**, recording an approved mint transaction crediting the reserve and saving and restoring the caller's `app.txn` so the mint and the move file under different transactions. The defect it replaced was a caller forgetting to record the credit, so the guard makes forgetting impossible rather than merely discouraged.

`_move_tokens` takes its rows `for update skip locked` and re-asserts the source's ownership in the `UPDATE` itself. `SKIP LOCKED` rather than a plain `FOR UPDATE` because blocking would serialize every payout in a busy venue behind one another; skipping makes concurrent draws disjoint and turns `RR003` from "the holder lacks the tokens" into "the holder lacks _available_ tokens", which is the accurate claim and is retryable. It also carries no `ORDER BY`: tokens are fungible, so the ordering pinned nothing observable, while making concurrent draws contend for exactly the same lowest ids and talking the planner out of the composite indexes onto a `tokens_pkey` walk past every token already spent — 35ms per transfer on a 500,000-token fixture against 0.05ms without it. **A seventh token-moving RPC must call `_move_tokens` rather than reimplement the select-then-update.** [supabase/tests/rpc/move_tokens_rpc.sql](supabase/tests/rpc/move_tokens_rpc.sql) pins the contract, including a structural assertion that the locking clause is still there.

Balances are `count(*)` over `tokens`, and the app used to read them by fetching one row per token and taking the array length in the browser. PostgREST caps a response at `max_rows` (1000) and truncation is not an error, so those counts silently stopped at 1000: a quarter-million-token reserve reported 1000, and the affordability check refused submissions their authors could pay for. Counting now happens in the database — `currency_holder_counts`, `scholar_balances`, and `{ count: 'exact', head: true }` at the call sites.

`_welcome_volunteer` (the helper behind `create_volunteer` / `accept_role_invite`) moves real tokens rather than recording a proposal. It used to insert a _proposed_ venue→scholar transaction of placeholder UUIDs for a minter to approve later, which contradicted DESIGN's "minted and given" and put a human approval between a newcomer and the tokens they had just volunteered to earn — most painfully for someone volunteering in order to afford a submission. It now mirrors `approve_transaction`'s venue-source branch: draw from the venue's reserve, mint only the shortfall into the reserve first, move the tokens, and record one **approved** transaction. It records a **second** approved transaction too, crediting the reserve for the tokens the shortfall minted — and that is the part that was missing until [20260902000000](supabase/migrations/20260902000000_shortfall_mints_are_recorded.sql). Both token writes were attributed through `app.txn`, and that was mistaken for the whole story. Attribution says which transaction _touched_ a token; conservation asks whether anyone was _credited_ for its creation. The shortfall mint was attributed and uncredited, so every venue whose reserve ever ran short held tokens its own history did not account for, with `expected` sitting permanently below `actual` by the number minted. Production's nightly check found it on 2026-08-30; see §reconcile_ledger. It returns the number of tokens granted (0 on each no-op path) and both callers pass that back as `welcome_granted`, so the confirmation can state the amount instead of promising tokens that may never have been granted — the three conditions that decide it are not ones the client can evaluate without re-deriving the rule. Changing a function's return type is not something `create or replace` will do, so the migration drops it first. The first of those conditions is scoped to the venue: `create_volunteer` and `accept_role_invite` count the scholar's existing volunteer rows through a join on `roles.venueid`, because `welcome_amount` is one venue's standing policy in one venue's currency. They previously counted volunteer rows platform-wide, so a scholar who had ever volunteered anywhere received nothing at every venue they joined afterward — silently, since the grant's only outward sign is the amount in the confirmation.

Each RPC that moves tokens also publishes the transaction id responsible through the `app.txn` GUC immediately before the write, and clears it immediately after, so the token ledger can record _why_ each movement happened — see [Token ledger](#token-ledger). Five of them — `mint_tokens`, `transfer_tokens`, `complete_assignment`, `_welcome_volunteer`, and the per-editor loop in `mark_submission_done` — move tokens before the transaction row exists, so they generate its id up front with `gen_random_uuid()` and insert it explicitly rather than taking it from `returning id`. `approve_transaction` already receives the id as a parameter, and `create_submission` writes each author's charge before moving that author's tokens, so both set the GUC from an id they already hold. The two loops set it per iteration, not once per call: each author charge and each editor payout is a separate transaction, and one GUC for the whole function would file every movement under the last id.

For tokens, the RPCs are not merely the preferred path but the **only** one. `INSERT`, `UPDATE`, and `DELETE` on `public.tokens` are revoked from `authenticated` and `anon`, so a direct PostgREST write fails with `42501`; the remaining policies are explicit denials that document the intent and let the pgTAP suite assert it. This closed a hole in which the owning scholar could `PATCH /rest/v1/tokens` and reassign a token to anyone with **no `transactions` row written at all** — and, because the UPDATE policy's `WITH CHECK` was `true` and so pinned nothing about the resulting row, could also rewrite a token's `currency` and counterfeit value in a currency they were never granted (a balance is `count(*)` of token rows in that currency). Because the RPCs are `SECURITY DEFINER` and owned by `postgres`, the revoke does not touch them.

## Realtime

Pages stay live by subscribing to Postgres change feeds. The wrapper is [src/lib/data/SupabaseRealtime.ts](src/lib/data/SupabaseRealtime.ts):

```ts
getRealtimeChannel(name, supabase, [{ table, filter }, ...], () => invalidateAll());
```

Each subscription declares the tables and row filters it cares about; the callback usually calls `invalidateAll()` to retrigger SvelteKit's load functions. Routes that depend on shared mutable state should add a channel rather than polling.

**Subscribe to `transactions`, never to `tokens`.** `tokens` holds one row per token, so moving N tokens emits N `postgres_changes` messages to every client watching that venue or that scholar, and each one re-runs every load function on their page: a 50-token welcome grant fired fifty full page refetches at the recipient, and minting a community's supply would fire a quarter of a million at everyone on the venue. [token_events.sql](supabase/schemas/token_events.sql) had always carried that reasoning as its explanation for staying out of the publication — "a 500-token mint would fan 500 rows out to every connected client, each firing `invalidateAll()`" — and it was equally true of `tokens`, which was in it. `tokens` was removed in [20260830010000](supabase/migrations/20260830010000_token_scaling_phase2.sql). Nothing is lost: only a transaction can move a token, so the `transactions` filters wake on exactly the same events, one row per movement whatever the amount.

`reloadOnChanges` also debounces, coalescing a burst into a single `invalidateAll()`. One user-visible action routinely writes several rows — a submission inserts a charge per author, an editor payout writes a transaction per editor — and each arrived as its own message.

**A reconnect reloads once.** Postgres Changes are not buffered: whatever changed while a socket was down (a laptop asleep, a network handoff) is never delivered, and supabase-js rejoins without saying so. Both subscription paths, `reloadOnChanges` and the header balance in the root layout, pass `onRejoin` ([src/lib/data/rejoin.ts](src/lib/data/rejoin.ts)) to `subscribe()`; it ignores a channel's first `SUBSCRIBED` and refetches on every later one, through the same debounce as real changes. Realtime Replay was considered (2026-12) and not adopted: it replays Broadcast only, and our messages are refetch signals, so replaying missed ones is no better than one refetch.

A consequence to be aware of: `handle()` also calls `invalidateAll()` after every successful write, and realtime callbacks land asynchronously after a write commits. Any component that holds in-progress user input (a partially-typed field, an open form) must keep a local working copy of that input and only sync from the load-function prop when it isn't actively editing — otherwise the next refetch will overwrite the user's input. [src/lib/components/EditableText.svelte](src/lib/components/EditableText.svelte) is the canonical example of this pattern.

The mirror of that rule applies to components that cache **server** data: cache only what the prop cannot supply, and key the cache on something that changes whenever the cache is actually invalid. [src/lib/components/Transactions.svelte](src/lib/components/Transactions.svelte) is the example. It renders the first page straight from the prop and caches only pages 1..n, which it pages in by absolute offset and so cannot get from anywhere else. It once cached the first page too, keyed on the row ids — and a row's mutable fields don't change its id, so approving a transaction left the row rendering as proposed with its Approve button still live. A cache key can only describe the fields someone thought to name; not caching what the prop already holds is what makes the whole class of staleness unrepresentable.

`handle()` **awaits** that `invalidateAll()`, so it resolves only once the load functions have rerun and the page data reflects the write. That matters to anything that reads a prop straight after saving: while it returned early, every caller was handed "success" while its props were still the pre-write values, and a component that synced from them at that moment showed the old text until the refetch landed and then flipped to the new one. Because the data is current by the time the promise settles, a component may take its value back from the prop on success — which is also how it learns when the server kept something other than what was typed, as `VerifyEmail` does by leaving the stored address alone until the new one is verified.

## ORCID profile mirror

`public.orcid_profiles` caches the narrow slice of a scholar's **public** ORCID record that
DESIGN.md's Scholar route describes. One row per scholar, keyed on the scholar rather than
the iD so PostgREST can embed it from any query that already has `scholars` in it.

**Why a cache at all, rather than fetching on view.** Three of the four surfaces that show
it are lists — the volunteers roster, the assignment table, the assignment form — and a
list cannot fetch per row. Fetching on view would also put a third party's availability on
the critical path of a page that already runs a dozen queries.

**Where the fetch runs.** `supabase/functions/orcid/`, called from Postgres over `pg_net`,
authorized by the same `secret_key` vault secret and `requireSecretKey` gate as `resend`
and `remind`. Two alternatives were weighed and rejected: a SvelteKit `+server.ts` route
cannot write the table, because nothing under `src/` holds a privileged key and adding one
would be the first server-side secret in the app; and `pg_net` straight from the database
would put ORCID's deeply nested JSON into plpgsql, where vitest cannot reach it. The shape
is `send_email()`'s, deliberately: a database event fires a best-effort post and never rolls
back its caller.

The parser lives in `supabase/functions/_shared/orcidProfile.ts` and is re-exported from
`src/lib/data/orcidProfile.ts`, the same split as `_shared/emailShell.ts` — Deno bundles
only what is under `supabase/functions`, and vitest collects only `src/**/*.unit.ts`. The
shared module must stay dependency-free pure TypeScript; a Deno global in it breaks the
Vite build of the whole app. The edge function is a thin shell around it on purpose: there
is no test harness for edge functions in this repo, so logic that lives there is logic
nothing checks.

**Claiming, and why the order matters.** `private.claim_orcid_refresh` stamps
`fetch_attempted_at` **before** asking the function for anything. That is what makes the
six-hour cooldown a stampede guard rather than a hope: ten editors opening the same roster
claim once between them. `public.request_orcid_refresh` is the authenticated entry point,
clamped to one batch; `public.backfill_orcid_profiles` is the steward-gated bootstrap,
which takes the oldest never-fetched slice and is re-runnable until it returns 0. `_force`
bypasses the staleness clocks but never the cooldown, so no caller can turn any of this
into a flood.

**Two clocks.** Profile sections refresh at 30 days, works at 90. Works are the only
expensive fetch — 787KB uncompressed for a prolific record against 8.3KB for the other
three sections combined — so they are asked for per scholar only when their own clock has
expired. `Accept-Encoding: gzip` cuts that 13–21×, and it is the only bandwidth lever
there is: ORCID sends no `ETag`, no `Last-Modified`, and ignores `If-Modified-Since`.

**The counting trap.** `/works` returns groups, and each group holds one summary per source
that claimed the work — Crossref, Scopus, the scholar themselves. `work_count` is the number
of GROUPS. A real record measured here holds 46 works across 50 summaries, so counting
summaries would report a number visibly wrong to the person it describes. The preferred
summary within a group is picked by how much of what RR displays it carries, then by
put-code, because row order within a group is not guaranteed between responses.

**The duplicate trap**, which is the counting trap's sibling and cost a scholar a working
page. An ORCID record may legally hold the same work in two groups and the same external
identifier twice, and real records do — one measured profile carried its ResearcherID twice
over. The lists rendered from it are therefore **unkeyed** `{#each}` blocks, on purpose:
neither a work nor a link has an id, so the only key available is its own content, and a
duplicate key throws in Svelte — in production as well as in development. That throw escapes
hydration, and what it leaves is a page drawn, styled, complete, and wired to nothing, with
every button on it silently dead. See Hydration failure below for the net under that.

`workKey`/`linkKey` in [orcidProfile.ts](supabase/functions/_shared/orcidProfile.ts) are the
single answer to what counts as the same entry, used by the parser when the mirror is written
and by [orcidProfileView.ts](src/lib/data/orcidProfileView.ts) when it is read — the second
because rows mirrored before the parser deduplicated are still in the table, and works are on a
slow refresh clock. Both are deliberately conservative: two works with different DOIs are never
merged, and without a DOI it takes title, year AND journal to match, because "Editorial" is a
real title a person may hold several distinct instances of. `work_count` is untouched by any of
this — it is still the number of groups, which is how many works the record holds.

**Journals over the whole record.** `works` keeps only the five newest, which cannot say
whether someone has _ever_ published somewhere. `work_journals` can: every journal or
proceedings title across all groups, with how many works name it, most frequent first and
capped at 100. It is what the volunteers roster matches against a venue's relevant venues
(see Reviewer fit below). It is read only by that ranking and the settings preview, through
`getVenueVolunteerJournals`, never by the roster's own query, so the list query still
leaves the jsonb payloads behind. Its migration cleared `works_fetched_at` so existing rows
fill on their next claim rather than after the 90-day works clock.

**Failure is always terminal in the row**, so the cooldown always advances: `ok`,
`not_found` (404/409, cached rather than retried forever), or `error` with a failure count
driving backoff. Partial success is per-section — if `/person` answers and `/employments`
fails, the keywords are written and the employment columns are left alone, because a
partially refreshed row is strictly better than one emptied by an unrelated failure.

**Deliberately not:**

- **Not audited.** `log_audit_event()`'s no-op skip compares whole rows and
  `fetch_attempted_at` changes on every refresh, so this would instantly become the audit
  log's highest-volume writer — into a table already documented as more sensitive than any
  it records. Nobody will ever ask who changed one of these rows; the answer is always the
  edge function. And the recovery argument does not apply: this is the one table in the
  schema that a restore can simply re-fetch.
- **Not in the realtime publication.** `SupabaseRealtime` calls `invalidateAll()` on
  changes, so a batch refresh would reload every subscribed client for data nobody is
  watching.
- **Not writable by anyone.** No INSERT, UPDATE or DELETE policy exists, and the table-wide
  grants are explicitly revoked from `anon` and `authenticated`, and the SELECT grant
  **names its columns** and leaves `fetch_detail` out: its comment always said
  it was never rendered to a visitor, but a table-wide grant made it readable by anyone over
  PostgREST, and not-rendered is not not-readable. `getORCIDProfile` names its columns for
  the same reason — a `select()` reaching for `*` is now refused outright.
- **Not warmed by anonymous visitors.** `request_orcid_refresh` is `authenticated`-only, so
  an anonymous visitor to a cold profile sees the ORCID link and nothing else. The editors
  this exists for are always signed in, and leaving anon out closes a crawler-driven path
  into ORCID's daily budget.
- **No cron job.** The read-driven claim plus the steward backfill covers it; see Scheduled
  jobs below.

**Populating it.** `backfill_orcid_profiles` is steward-gated and reachable from a card on
`/about`. It needs a UI because the obvious alternative does not work: a steward running the
function in a SQL editor is refused, since there is no `auth.uid()` in that session and the
function checks `isSteward()`.

**Rate limits.** The anonymous public API allows 12 requests a second and 25k reads a day
**per IP**, and edge egress IPs are shared. Registering a free Public API client raises the
daily cap to 100k and makes the budget ours rather than the IP's.

The token is the `ORCID_PUBLIC_TOKEN` **function secret** — `Deno.env.get`, as `resend` reads
`RESEND_API_KEY` — and deliberately not a vault secret. The vault holds what the _database_
needs, and `supabase db push` copies vault values to the remote project with no opt-out
(supabase/cli#3815), which has already clobbered a hosted secret once. Nothing in CI sets it;
like `RESEND_API_KEY` it is a Dashboard entry, so `npm run orcid:token` exists to mint a token
and prove it reads before anyone deploys it. Absent is the tested default and the path every
test exercises.

**A bad token is worse than no token, and the code is built around that.** Measured against
the live API: a read with no `Authorization` header returns 200, and the same read with a bad
bearer returns 401 — so a mistyped, expired, revoked, or sandbox-issued token would otherwise
break every read rather than degrade. On a 401 the function retries that request anonymously,
records the refusal in `fetch_detail`, logs it, and stops sending the token for the rest of
the batch rather than paying a doubled round trip per request. A wrong secret therefore costs
one extra request per cold start and nothing else.

**Staging gets no token.** It authenticates against the ORCID _sandbox_, but the mirror always
reads production `pub.orcid.org`, so a sandbox token would 401 every read — and staging's
sandbox iDs resolve to nothing on production regardless.

`fetch_rate_limited_at` records when ORCID last answered with 429, in its own column because
`fetch_status = 'error'` counts 500s, timeouts and parse failures too, and only the 429 says
the daily budget is the problem. `orcid_mirror_health()` aggregates it for the steward card on
`/about`; the warning there appears only when the count is non-zero, since a permanent
"0 rate limited" line would stop being read long before the day it mattered.

## Email pipeline

Email is **application email** — transactional, reminder, and contact-email verification — all sharing one branded visual identity, and all replyable: a send carries `Reply-To: stewards@reciprocal.reviews` (see Addresses below) unless the row names its own, which the new-volunteer notice and the call for volunteers do, and which every row with a `venue` gets on insert (see Venue reply path below). The branded footer follows the header rather than repeating a fixed sentence. It has four variants: about a venue with or without a reply address, and not about a venue with or without one. A venue footer names the venue by its short name (`send_email()` passes `venue_title` and `venue_path`, which `resend` hands to `renderBrandedEmail` as its trailing `venue` argument) and sends questions about it to its editors, linking the venue page; every variant names `stewards@` only as the route to help with the platform itself, and sends bugs and feature requests to `ISSUES_URL`; `renderBrandedEmail`'s `replyTo` argument is trailing and optional, so the `remind` cron keeps the default without changing. Its `copied` argument is trailing for the same reason, and decides whether the footer mentions **Reply All** at all. That clause used to be unconditional, which was true of the only message carrying its own `Reply-To` at the time — the new-volunteer notice, addressed to one holder of a venue's top role and copying the rest. It is false of a call for volunteers, which is N private copies on purpose, and false of a new-volunteer notice at a venue with a single holder. Only the `resend` consumer knows the row's `cc`, so it is the one caller that answers the question. This is the same rule the custom footer exists to serve: a footer the reader would believe, pointing at a group that does not exist, is worse than no footer at all. (Supabase GoTrue no longer sends auth email: sign-in is ORCID and email verification is app-level, so the auth-email path is dormant — see below.) Templates are English only: there is no mechanism yet to solicit a scholar's language preference.

### Application emails

Server code never calls Resend directly. The producer / consumer split is:

1. **Producer.** Application code calls `emailScholars(scholars, templateKey, args)` (in [SupabaseCRUD](src/lib/data/SupabaseCRUD.svelte.ts)), which goes through the `queue_email` RPC. **Direct INSERT into `emails` is revoked** from `authenticated` and `anon`: inserting a row sends branded mail, so an insert policy meant any signed-in user could name any recipient with any body — an open relay from `notifications@reciprocal.reviews`, and self-service ORCID sign-up makes "authenticated" a low bar. `queue_email` resolves recipients server-side from scholar ids (skipping anyone without a verified contact email, which is what enforces "never notify an unverified address", and anyone who has silenced the notice — see Optional notices) or, for `ProposalCreatedEditors`, from the proposal's own editor list. It accepts **no message body at all**. Choosing the ids is still the producer's job, and usually it can do that with what it can read; the exception is `NewOffer`, whose recipients — the approved holders of the approving role on the submission, and nobody at all if none is seated (there is deliberately no fallback to the editor or the admins; see DESIGN.md) — are assignments the volunteer cannot see, so `createAssignment` asks the `SECURITY DEFINER` RPC `offer_notice_recipients` for them, which answers only a caller who has offered for that role on that submission. There are two siblings: `queue_steward_email` for mail to the steward alias, and `queue_reminder_email` for the cron, which has no `auth.uid()` to offer and so cannot use `queue_email` itself.
2. **Consumer — `resend` function.** [supabase/functions/resend/](supabase/functions/resend/) posts to the Resend API, wrapping the body in the shared branded HTML shell ([supabase/functions/\_shared/emailShell.ts](supabase/functions/_shared/emailShell.ts)) and sending both an HTML and a text/plain alternative. In local dev (when `PUBLIC_SUPABASE_URL` points at 127.0.0.1) it logs to the console instead. **It requires the caller to present one of the project's secret keys** ([\_shared/auth.ts](supabase/functions/_shared/auth.ts)) — see Edge function authorization below. The `remind` function carries the same guard.
3. **Recipients are a list, not a name.** `emails` carries `cc text[]` and `reply_to text` alongside `email`, so a notice meant to be _one shared thread_ is one row and one send — the first recipient addressed, the rest copied — rather than N messages that never converge. Both are more recipient surface than `to`, so the open-relay rule tightens rather than loosens around them: neither may ever be written from a value that crossed the API. `queue_email` and `queue_steward_email` take no parameter for either. The writers are `_notify_new_volunteer`, `queue_call_for_volunteers` and the `resolve_venue_reply_to` trigger, and each resolves every address from `scholars.email`. `cc` is null rather than empty when there is nobody to copy (a `CHECK` enforces it), because Resend treats `cc: []` as a malformed field and rejects the whole send — a rejection `pg_net` swallows, so the mail would vanish rather than fail.

   Two things key on addresses rather than ids and so had to learn about these columns: `forget_scholar` scrubbed `where scholar = … or sender = …`, which matches neither, so an erased address would have survived in mail about other people; and `export_scholar_data` reported only mail addressed to a scholar, omitting notices they were copied on. Both now resolve the address first — in erasure's case _before_ `scholars.email` is nulled, which is the only reason it is still reachable.

4. **Venue reply path.** A `BEFORE INSERT` trigger, `resolve_venue_reply_to`, gives any row with a `venue` and no `reply_to` the address from `venue_reply_to(venue)`: `venues.reply_emails`, joined by commas, if the venue chose any, else the first entry in `venues.admins` with a verified email, else null (stewards@). `emails.reply_to` stays text, so a single address posts to `resend` exactly as before; `resend` splits it and sends Resend an array. The addresses are unverified free text, so the column's CHECK holds each to at least `resend`'s own rule, `resend` drops a malformed one rather than refusing the send, and `forget_scholar` removes an erased scholar's address from both columns and keeps the rest. It is a trigger rather than a line in each producer because the producers are many — `queue_email`, `queue_reminder_email`, `queue_thanks_emails`, `create_volunteer` — and the rule is one. `NewVolunteer` is exempt: its reply path is the volunteer or nothing, since its readers are the editors themselves. The three assignment notices — `AssignmentApproved`, `SubmissionsAssigned` and `SubmissionsAssignedEditor` — get their `reply_to` from `queue_email` instead: the caller's own verified `scholars.email`, never an argument, so a reply reaches whoever made the assignment ([20261224000000](supabase/migrations/20261224000000_assignment_reply_to.sql)). With none, the trigger gives them the venue's address as usual. Producers name the venue through `queue_email(..., _venue)` and `queue_reminder_email(..., _venue)` (`emailScholars`' trailing `venue` argument on the client). `_venue` is not authorized against the caller; the residual is the one `queue_email` already carries, since a caller who tags mail with an unrelated venue chooses no prose and no address, only that replies to a fixed template reach that venue's first admin, and `emails.sender` records who did it. Setting `venue` also makes the row readable by that venue's admins through the `emails` SELECT policy, which nothing in the application reads.
5. **Rendering happens at send time, not at the call site.** Rows carry `event` + `args`; the `resend` function renders them from the registry, which now lives at [supabase/functions/\_shared/templates.ts](supabase/functions/_shared/templates.ts) (re-exported from `src/email/templates.ts` for app code) so both runtimes share one source of truth. `subject`/`message` are nullable and null for such rows — `event` + `args` is a complete, re-renderable record. A caller can choose the template and its argument _values_ but cannot author prose, and `renderEmail` defangs URL schemes in argument values (`https://x` → `https[:]//x`) so a supplied value cannot become a clickable link inside branded mail. Templates opt specific positions out via `urlArgs` when the link is server-generated — only `VerifyEmail` and `AuthorInvited` do, which is why `queue_email` refuses to queue either. A template may also list positions in `omitWhenBlank`: a paragraph mentioning one of them is dropped when that argument is blank, so an optional field (`CompensationRequested`'s note) never arrives as an empty quotation.
6. **Reminder cron — `remind` function.** [supabase/functions/remind/](supabase/functions/remind/) is invoked daily at 22:00 UTC by a `pg_cron` job (`remind-daily`) defined in `supabase/migrations/`. It emails scholars with stale availability (fixed 90-day staleness, 30-day dedupe), and runs venue-scoped reminder families in `getVenueReminders`, all sharing one cadence gate — `venues.transaction_reminder_frequency_days`, stamped to `venues.transaction_reminder_time`, stamped for every due venue including those with nothing outstanding so the frequency is honored rather than re-checked daily. It is the only producer that runs outside the SvelteKit process. The same function also runs the **Monday volunteering digest** when a second job, `volunteer-digest-weekly`, posts `{"job": "volunteer-digest"}` to it — see item 9.

   It used to be the only producer outside the **pipeline** as well: it wrote its own subjects and paragraphs and posted them straight to Resend, never touching `public.emails`. That single fact caused four separate problems — the reminders could not be silenced, they left no row in the mail log, they got no delivery reconciliation, and they were missing from the `export_scholar_data` download that is supposed to count every message a scholar was sent. They now render from the registry like everything else and go in through `queue_reminder_email`, so all four follow from going through the table rather than needing four fixes. Nothing in the cron builds a link's origin any more either; templates own their URLs and `{origin}` is resolved at send time, the same as for every other email.

   The families are: proposed **venue-sourced** transactions → admins + minters; proposed **scholar-sourced** charges → the charged scholar (a co-author's unpaid share; the earlier code skipped these with `if (!transaction.from_venue) continue`, so the one person who could pay was the one person never asked again); **requested compensation** → the seated approver, else the submission's priority-0 editors, else the venue's admins (each tier minus the requester and anyone conflicted), mirroring `request_compensation`; **submissions ready to mark done** → their priority-0 editors; and **submissions still waiting for an editor** → the venue's editors and admins.

   Two of them reuse an existing preference rather than owning one, because chasing a thing is the same subscription as being told about it: the editor-waiting reminder reuses the `SubmissionsNeedEditors` template outright, and `CompensationPending` defers to `CompensationRequested`, as do the two fallback-tier request templates. `CompensationPending` is one email per scholar per venue with a separate count for each tier; a count of 0 is passed blank so `omitWhenBlank` drops its paragraph. Only `SubmissionChargeReminder` is consequential — nobody opts out of being told they owe money, and that reminder exists precisely because the first notice can be missed. Three families used to gather a scholar's links from every venue into one message; their templates are venue-scoped, so the grouping is too, and somebody who admins three venues now gets three messages that are each actionable rather than one that is not.

   Two of those deserve their rules stated, because both are about _not_ sending mail. Compensation reminders key on `assignments.compensation_requested_at` rather than on `approved and not completed`: the latter describes a review still in progress just as well as it describes finished work, and a reminder that fires on both is one approvers learn to delete. Ready-to-mark-done reproduces `mark_submission_done`'s own blocker rule — every approved non-editor assignment compensated, at least one of them actually compensated, and an uncompleted priority-0 assignment to notify — so the reminder cannot suggest an action the RPC would refuse. The compensation tiers are `request_compensation`'s, computed again in TypeScript here because the function reads with `service_role` and so gets no help from the policies; it fetches the pending submissions' `conflicts` to drop conflicted approvers as the RPC does. Change one and change both. `CompensationPending` also carries up to three JSON lists (`compensationListArgs`), which `formatCompensationList` escapes and renders at send time. If their details can't be read, the counts still go out.

7. **Server-side fan-out — thank-you notes.** Author thank-you notes to reviewers (#22; the `thanks` table, vetting toggled by `venues.vet_thanks`) need privileged recipient resolution: the author may not see who reviewed their submission. The note bodies are still rendered from the `Emails` registry in `templates.ts` like every other email (`ThanksPendingReview` / `ThanksReceived` / `ThanksDeclined`), but the fan-out goes through the `queue_thanks_emails` RPC (`SECURITY DEFINER`) instead of `emailScholars`. The caller passes only the note's id and an audience; the RPC resolves the audience (the submission's approved assignees / the venue's vetters / the author), reads every value the email shows — the note's own text, the decline reason, the venue path, the submission — from the note's row, and inserts rows into `emails` with `subject` and `message` null, so the body is rendered and escaped at send time like any other, and with `sender = null` so a recipient can't read the author's id off the email row. Until [20260927010000](supabase/migrations/20260927010000_render_thanks_at_send.sql) the CRUD layer rendered the copy and passed it in, and `resend` sends a row's own subject and message as they are — so an author calling the RPC directly could mail a venue's editors (and, with vetting off, its reviewers) any subject, body and links under the platform's name. `decline_venue_proposal` had the same shape (stewards only) and was changed with it; it now takes the proposal's id and reads the title from the row. Its per-audience authorization is also what stops an author from bypassing vetting to message reviewers directly. The `resend` consumer brands and delivers these rows like any other.

8. **Server-side fan-out — calls for volunteers.** A venue's editor or admin writes a short personal note to the volunteers of one role that takes offers (`queue_call_for_volunteers`), asking them to come and volunteer. It is the only mail whose prose a person composes, and the way it stays inside the pipeline's rule is that the note is **one template argument, not a body**: the RPC builds the other five arguments server-side, leaves `subject` and `message` null, and the `resend` function renders `CallForVolunteers` from the registry at send time — which escapes the note and defangs any URL scheme in it. So a caller chooses what one paragraph says and nothing else: not the subject, not the recipients, not a link. `queue_thanks_emails` and `decline_venue_proposal` now hold to the same contract, taking ids only; until 20260927010000 they took a caller-rendered subject and body (item 7).

   Two differences from `queue_email` are deliberate. It **authorizes against the venue** — `isAdmin(venue) or isPriorityZero(venue)` — where `queue_email` does not check the caller's relationship to a recipient at all. That residual is affordable there precisely because the caller supplies no prose; here they do, so the check cannot be skipped. And it writes **one row per recipient**, never a `cc`: the new-volunteer notice cc's because a welcome should converge into one thread, while these readers are a venue's reviewers, who must not learn each other's addresses — and a role that takes offers routinely holds more than the 50 addresses Resend accepts on one send. The sender must have a verified contact address, since `reply_to` is resolved to it; the send is refused rather than falling back to `stewards@`, because a personal letter nobody can answer is worse than none.

   `call_for_volunteers_status` is its read half, behind the same authorization. It answers two things the client cannot: how many volunteers would **actually** receive the message — the same predicate the fan-out uses, so the number the form shows is the number that goes out — and when the venue last asked. The count matters because a client-side count of a role's volunteers would include people the send skips, and the interface would promise more than the feedback banners then report. The last-sent half is there because `emails`' SELECT policy admits venue **admins** only, so a priority-0 editor cannot read their own venue's mail log, and widening that policy would disclose every notice and address at the venue to answer one question. There is deliberately no rate limit — an editor decides when their community needs asking — so this informs that judgment rather than gating it.

9. **The Monday volunteering digest.** Every available volunteer of a role that takes offers gets one email a week listing the submissions still open to volunteers in their roles ([supabase/schemas/volunteer_digests.sql](supabase/schemas/volunteer_digests.sql)). All of the deciding is in SQL, in `volunteer_digest_candidates`: who is eligible (including `private.holds_role_without_offers`, the per-venue rule that skips anyone who also holds a role there that takes no offers, which `queue_call_for_volunteers` and `call_for_volunteers_status` share so the count shown before sending is still the number sent), which submissions each is offered (its `open_seats` leaves out any submission closed to volunteering), the order (most people missing, then the most expertise keywords matched, then oldest), the cap of seven per venue with the rest counted, and a SHA-256 **fingerprint** of each scholar's full (submission, role) set. It returns each scholar's digest already in the shape the `VolunteerDigest` template renders, or null when there is nothing new. It did this ranking in the edge function first; at 2,000 volunteers across 20 venues of 100 open submissions that was 27 MB per page of 200 scholars, past what an edge function's 2 s of CPU and 256 MB can parse, and the finished digests are 330 kB. Keyword matching uses `private.expertise_keys`, the SQL twin of `expertiseTags` in [\_shared/expertise.ts](supabase/functions/_shared/expertise.ts) (which the volunteers roster uses for its chips); the pgTAP suite puts the same cases to both.

   Each page is the scholars who have **waited longest** — never sent a digest first, then longest since their last. The `remind` function hands each digest to `queue_volunteer_digest`, which takes a per-scholar advisory lock, refuses a digest inside six days or with the fingerprint last sent, re-checks the address, availability and preference, inserts the row (with the `venue` the candidates function returns when the whole digest is at one, so a reply reaches it) and stamps `sent_at`; scholars with nothing to send (no open submissions, or an unchanged list) are stamped `checked_at` by `mark_volunteer_digests_checked`, one call per page. Everyone stamped drops out of the set, so there is no cursor: the function reads the front of the queue until a page brings nobody new. The fingerprint is deliberately the set, not the order or the counts: a list whose only change is that a paper gained a reviewer is the same list.

   The function queues about six a second, because every queued row is posted to Resend within moments and Resend allows ten a second per team, and it stops starting sends after 110 s, inside the runtime's 150 s — about 650 digests a run, measured locally. So the job runs **every five minutes from 12:00 to 15:55 UTC** on Mondays, 48 runs and roughly 28,000 digests; each run carries on where the last stopped, the six-day gate means nobody is sent twice, and runs never overlap. Longest-waiting-first is what keeps a Monday too big to finish fair: whoever it did not reach goes first the next week, rather than the same people missing out every week, which is what paging by id did. At 16:00 a second job, `volunteer-digest-backlog`, runs `report_volunteer_digest_backlog()` in the database — so it reports even if the function never ran — and emails the steward inbox (`VolunteerDigestBacklog`) with the number still owed a digest, if any. Past about 25,000 volunteers Resend's rate is the limit, and the next step is its batch endpoint (100 emails a request), which would change the send pipeline. The cron passes `timeout_milliseconds := 145000` because pg_net's five-second default would abandon a paced run.

   The digest is **one argument holding JSON**, not a pre-rendered body: the template declares it with `digestArg`, and `formatVolunteerDigest` in the registry renders it at send time, escaping and defanging every scholar-supplied string (venue and role names, titles, keywords), requiring integer counts and a path matching `^[a-z0-9-]+$`, and building each link from the trusted origin. A malformed payload throws, so `resend` answers 400 and the row is marked failed rather than half-rendered. The row is not scrubbed by erasure: `volunteer_digests` holds an id, a time and a hash of submission ids, which says no more than the `VolunteerDigest` row erasure already keeps in the mail log, and erasure sets `available` false so nothing further is sent.

**Delivery is recorded, not merely attempted.** `net.http_post` is asynchronous: it returns a handle the instant the request is queued, and the HTTP outcome lands later in `net._http_response`. `send_email()` used to discard that handle, so a missing vault secret, a message Resend refused, and a delivered message were indistinguishable afterwards — and a scholar was told "we sent you a link" in all three cases. `public.emails` now carries `request_id`, `delivery` (`queued` / `sent` / `failed` / `unknown`), `delivery_detail`, and `delivery_at`, for **all** mail rather than verification alone: the trigger is generic, and "which of last week's notices never left the building" is worth being able to ask about any of them. Rows written before the columns existed keep `delivery = null`, meaning "nothing was recorded" — deliberately not backfilled to `'sent'`, which would put a reassuring lie in the one column that exists to be honest. The two paths that never reach pg_net at all (an unset `secret_key`/`supabase_url`, and a `net.http_post` that raises synchronously) now write a terminal `failed` alongside the warning they already raised; delivery stays best effort and still never rolls back the caller's transaction. The state is written by an `UPDATE ... where id = new.id` rather than by assigning to `NEW`, because this is an AFTER trigger — and it stays AFTER deliberately: a BEFORE INSERT trigger runs before the table's CHECK constraints and foreign keys, so moving it earlier to make `NEW` writable would hand the message to Resend and only then discover the row was about to be rejected.

**`reconcile_email_delivery` turns pg_net's answers into verdicts**, on a five-minute `pg_cron` schedule ([20260910010000](supabase/migrations/20260910010000_email_delivery_status.sql)). It runs on a schedule rather than resolving on demand because `net._http_response` is **UNLOGGED** — a restart truncates it — and pg_net garbage-collects it at `pg_net.ttl`, six hours by default. A 24-hour verification link outlives that four times over, and the scholar most likely to ask "did that ever arrive?" is the one who comes back tomorrow, by which time the answer would be gone. Its scan is bounded the way `reconcile_ledger` learned to be: `delivery in ('queued','unknown')` makes `sent` and `failed` terminal, a seven-day floor stops it asking forever about an answer that never came, and a **partial** index on `emails (time_sent) where delivery in ('queued','unknown')` sizes the work to the unresolved set rather than to all mail ever sent. Re-checking `unknown` is what makes it self-correcting, and two runs back to back are a no-op. A request with no response and no answer for fifteen minutes becomes `unknown` rather than `failed`, because the two causes — the worker never ran, or the answer was discarded before the job looked — are genuinely different and neither is knowable from here; claiming the mail failed would be a guess. The status code survives into `delivery_detail`, since the `resend` function answers **502** when Resend refused the message and **400** when it could not render it, and those are different faults with different fixes. Unlike `reconcile_ledger` it emails **nobody**: a steward notification is itself a row in `public.emails`, so if delivery is broken the notice about broken delivery fails too, is marked failed on the next pass, and produces another — a loop driven by a job that runs every five minutes. Signal reaches people through the columns, the Postgres log, and the scholar's own profile. The e2e suite runs without an edge runtime, so every send in it genuinely fails; [global-setup.ts](end2end/global-setup.ts) therefore unschedules this job for the run, or it would truthfully but unhelpfully mark each of them failed mid-suite.

**Links point at the sending environment.** Templates carry an `{origin}` token rather than a hardcoded host. `send_email()` reads the `site_url` vault secret — the same one that builds the verification link — and passes it in the POST body; `resend` resolves the token at render time and gives it to the branded shell for the wordmark link. `site_origin()` (`SECURITY DEFINER`, granted to `service_role` alone) exposes the same value to anything outside the table; the `remind` cron used to need it and no longer does, since its rows are rendered at send time like the rest. Everything falls back to `https://reciprocal.reviews`, so a project that never configures the secret is unchanged.

Venue links are the one deliberate exception to send-time rendering. A template owns the path in its prose (`{origin}/venue/$4/submission/$5`) and takes only the segment as an argument, and that segment is resolved to the venue's web address **at queue time** by the producer — `venuePath`/`venuePathOf` in [SupabaseCRUD](src/lib/data/SupabaseCRUD.svelte.ts), `coalesce(v.slug, v.id::text)` in `public._notify_new_volunteer` and `public.create_volunteer`, and a lookup map in the [remind](supabase/functions/remind/index.ts) cron. Queueing and sending are seconds apart (the `emails` AFTER INSERT trigger), so a rename cannot realistically overtake a message in flight; and if one did, the link still resolves, because the address it was renamed from is gone either way and the id form would have been no better.

The origin is resolved **in the template text, not through the argument path**, and that ordering is load-bearing twice over. Arguments have their URL schemes defanged unless the template declares the position trusted, so an origin arriving as an argument would render as `https[:]//…` and every link would be dead — which is exactly what was happening to `TransactionDeclined` and `TransactionDeclinedVenue`, whose whole link _is_ an argument; both now declare it via `urlArgs`. And the substitution happens before arguments are interpolated, so an argument value that happens to contain the literal `{origin}` stays literal.

**Calls to action are buttons; lists are lists.** The shell's `paragraphsToHtml` turns two kinds of block into something other than a paragraph. A block that is exactly `<rr-button href="https://…">Label</rr-button>` becomes a branded button, drawn as a table cell with the fill because several clients ignore padding and background on a bare `<a>`; it is a pseudo-tag rather than a syntax like `[Label](url)` because it starts with `<`, which every argument has escaped, so scholar-supplied text can never produce one. A block whose every line starts with `• ` becomes a `<ul>` with a hanging indent. Every link a template asks the reader to follow is a button, and a test in [templates.unit.ts](src/email/templates.unit.ts) fails on a bare link; the hand-written Supabase Auth templates in `supabase/templates/` draw the same button by hand. `htmlToText` keeps a link's address beside its text (`notification settings (https://…)`) so the plain-text alternative keeps its destinations.

**Buttons go through sign-in** (#191). `renderEmail` rewrites every `rr-button` that leads into the app to `signInUrl(base, path)` — `/login?next=<path>` — because almost every page an email points at shows a signed-out reader nothing useful, and mail is often read where they aren't signed in. Done over the rendered message rather than in each template, so a new template can't forget it and the digest's send-time buttons are covered. Paths in `PUBLIC_PATHS` stay direct (the verification link must work signed out); that list mirrors `PUBLIC_PREFIXES` in [requiresAuth.ts](src/lib/auth/requiresAuth.ts), which the edge function can't import, and a unit test keeps the two equal.

**Assignment notices say where the manuscript is.** `send_email()` also passes the venue's `review_system_url` and `payment_free`, read from its row at send time, so no caller can choose a link in branded mail. `renderEmail` takes them as `EmailContext`, and `assignmentParagraphs` writes the shared explanation.

**Optional notices say where to turn them off.** `send_email()` passes the row's `scholar` to `resend`, which asks `settingsUrlFor(event, scholar, origin)` for a link and gives it to the shell, which adds one sentence to the footer. The link is `signInUrl(base, '/scholar/[id]#notifications-[section]')`, the section being that of the **governing** preference, so a `silencedBy` notice lands on the control that actually silences it; it is absent for consequential mail and for mail with no scholar (the steward inbox, a proposal's listed editors). Built from the event and the scholar, never from the body, so pre-rendered mail gets it too. The sign-in half is described under Authentication.

**Optional notices.** A template carries `optional: true` to own a preference a scholar can silence, `silencedBy` to defer to another template's, and `defaultOn: false` to ship off and wait to be asked for. A template with none of those is consequential — a charge, a decline, a verification, an assignment, a privilege grant — and is always delivered.

The registry is the source of truth for what can be turned off, but it is TypeScript, and the question "may this scholar be sent this?" has to be answered inside `queue_email` at send time. So two small tables are a **generated copy** of those marks: `public.notification_preferences (key, default_on)` and `public.optional_emails (event, preference)`, produced by [src/email/notificationSeeds.ts](src/email/notificationSeeds.ts) (printed by `node scripts/notification-seeds.js`) and asserted to match by [templates.unit.ts](src/email/templates.unit.ts). A drifted copy would not fail loudly — it would mail people notices they had switched off — so the parity test is the thing keeping it honest, and the marks are pasted into a migration rather than edited by hand.

One predicate reads them: `public.notification_allowed(scholar, event)`, consulted by `queue_email`, `queue_reminder_email`, `queue_thanks_emails` and `_notify_new_volunteer`. That centralization is the substance of the change. The contract used to be that _the producer of an optional email checks that table before queuing_, and exactly one producer ever did — which is the real reason the scholar profile could only ever show one checkbox: marking a second template optional would have rendered a control that silenced nothing. A template with no `optional_emails` row matches nothing and is always sent, so a template accidentally missing from the seed keeps being delivered rather than going quiet, which is the safer way to be wrong about mail. `queue_email` applies the predicate in **both** of its queries, because the second builds the recipient list the caller is told it mailed and the interface renders that as a feedback banner.

`silencedBy` exists because routing the reminders through the registry created duplicate news: a notice, its plural form, and the reminder that chases it are one thing to a reader, and three checkboxes for it would be a worse settings page rather than a more capable one. `defaultOn` exists because "absence of a row means on" was a fine rule for one notice and a bad one for twenty-two — it would have opted every existing scholar into all of them at once. Declaring the default in the registry rather than backfilling rows keeps "adding a preference is one mark on a template" true.

Preferences live in `public.notification_settings (scholar, event, enabled)` rather than on `scholars` for two reasons: scholar metadata is world-readable, so a column there would publish everyone's mute list; and a nullable `venue` column added later gives per-venue muting without a rewrite, which no column can express. Absence of a row still means "no opinion" — it just no longer means "on". There is deliberately **no** column write boundary on that table, unlike `scholars` and `volunteers` — every column is part of "which of my own preferences this is", the row policy pins the only thing that matters, and revoking `scholar`/`event` would break PostgREST's upsert, which compiles to `on conflict do update set` over every column in the payload and is privilege-checked at plan time.

`event` **is** constrained, by a foreign key to `notification_preferences`, and that reverses a decision recorded in the schema file. It was left unconstrained on the reasoning that "an unrecognized key is simply inert, because nothing reads it" — true until `notification_allowed` began reading it. Combined with the missing column boundary above, an unconstrained column would have let any scholar insert `('me', 'SubmissionCharged', false)` and switch off the notice that they had been billed, which DESIGN.md makes an accountability property rather than a preference. The cost is that marking a template optional now needs a migration, which the original comment promised it would not; that promise was worth less than the guarantee.

To add a new email: add a key to the `Emails` map in `templates.ts` — with any link the reader should follow as its own `<rr-button>` paragraph — then send it — from application code via `emailScholars(...)`, or (when recipients must be resolved with elevated privileges, as for thank-you notes) via a `SECURITY DEFINER` fan-out RPC. There is deliberately no path that accepts a free-text address, a caller-chosen subject, or a caller-authored body. The one thing a caller may author is a **single bounded argument**, escaped and URL-defanged like every other, inside a template that owns the subject, the framing and the links — which is what the call for volunteers is, and the limit any future version of it should stay inside. If a new email needs recipients that aren't scholar ids, resolve them inside the RPC from a row the caller already had permission to write; and if it accepts prose, authorize the caller's relationship to those recipients there too, since `queue_email`'s residual is only tolerable for mail nobody wrote.

**Residual, deliberately deferred:** `queue_email` does not yet verify that the caller has a _relationship_ to each recipient, so a scholar can send a real template to a scholar they have no business emailing. That is bounded — no arbitrary prose, no external addresses, no attacker-supplied links — and attributable via `emails.sender`. Per-event authorization is a follow-up.

### Edge function authorization

`orcid` is the third, and it differs from the other two in one way worth stating: it accepts
only scholar ids and iDs the database itself chose, and writes only to a derived cache, so
it would not be an open relay even if the gate failed the way `resend` would. The gate still
applies — an open endpoint that fans out to a third party's API on request is still somebody
else's rate limit to spend.

Both functions are called only by the database — `resend` from the `send_on_email_insert` trigger, `remind` from the `remind-daily` cron — and both refuse callers that do not present one of the project's **secret** keys.

The check is deliberately a direct key comparison rather than a JWT claims check. Supabase's newer API keys (`sb_publishable_...` / `sb_secret_...`) are **opaque strings, not JWTs**, so there is no `role` claim to inspect; a claims-based check breaks the moment a project migrates key formats. Comparing the presented key against the keys the runtime injects works for both the legacy `service_role` JWT and the new secret keys, which is what lets the two formats coexist during a migration.

Three consequences worth knowing before touching this code:

- **`verify_jwt` is off** for both functions ([config.toml](supabase/config.toml)). The platform gate only understands JWT-shaped credentials and rejects the new API keys outright. That makes the handler check the _only_ gate, so it fails closed: if no secret key is present in the environment, every request is refused. It is also strictly narrower than `verify_jwt` ever was, since `verify_jwt` accepted any valid project JWT — including the public anon key.
- **The key travels on the `apikey` header**, not `Authorization: Bearer`, which is reserved for JWTs and rejects a new-format key as malformed. `send_email()` and the cron job both send it that way; the handler accepts either header so legacy callers keep working.
- **Local development needs `EDGE_SECRET_KEY`** in `.env`. Hosted runtimes inject `SUPABASE_SECRET_KEYS` and `SUPABASE_SERVICE_ROLE_KEY` automatically, but the CLI refuses to pass any `--env-file` entry beginning with `SUPABASE_`, so the local name cannot match the hosted one. The same variable seeds the `secret_key` vault entry, which is what keeps the local database and the local functions agreeing on one value.

**Edge functions are deployed by CI** ([staging.yml](.github/workflows/staging.yml), [production.yml](.github/workflows/production.yml)) alongside `supabase db push`. They were previously deploy-by-hand, which let a migration land against a stale function — a failure mode that is invisible, because `pg_net` swallows the resulting error and mail simply stops arriving.

### Addresses

[supabase/functions/\_shared/emailShell.ts](supabase/functions/_shared/emailShell.ts) owns both addresses, and re-exports them to app code through [src/email/emailShell.ts](src/email/emailShell.ts) so the Deno and SvelteKit sides cannot drift apart:

- **`FROM_EMAIL`** is `Reciprocal Reviews <notifications@reciprocal.reviews>`. The display name matters; without it clients render a bare address, which reads as no-reply automation.
- **`SUPPORT_EMAIL`** is `stewards@reciprocal.reviews`, for the platform itself rather than the venues on it. It is the `Reply-To` on every send whose row names no other (mail not about a venue, or about a venue with no verified admin), named in the shared footer, and surfaced in the interface by [src/lib/community.ts](src/lib/community.ts), which re-exports it rather than restating it, on `/contact`.
- **`ISSUES_URL`** is the GitHub issues page, named in every footer and re-exported by `community.ts` the same way, because bugs and feature requests belong where others can see them, not in the steward inbox.

It is a Google Group in collaborative-inbox mode, not a mailbox: mail reaches every steward's own inbox _and_ creates one thread they can assign and resolve. Its MX and SPF records live at the domain root, while Resend's live on the `send.` subdomain, so the two do not collide.

### Steward notifications

`ProposalCreatedStewards` and `ReconciliationFailed` go to `SUPPORT_EMAIL` via **`queue_steward_email(_event, _args)`** ([20260823000000_steward_inbox.sql](supabase/migrations/20260823000000_steward_inbox.sql)), with the address defined once in SQL by `steward_inbox()`.

It is a separate function from `queue_email` rather than another branch inside it, because it gives up that function's central safety property. `queue_email` is safe because it never accepts a recipient: it resolves scholars by id and skips any without a verified contact email. `queue_steward_email` does not accept a recipient either, but it does write to an address that belongs to no scholar and was never verified through that path. **The event whitelist is what replaces the missing check:** the function refuses any event outside the steward-notification set, so it cannot become a general channel into the mailbox least able to ignore what arrives. Its residual exposure has the same shape as `queue_email`'s: an authenticated caller chooses argument values but no prose and no links, and `emails.sender` records who did it.

This replaced a per-steward fan-out, for two reasons. The visible one is collaboration, since N private copies gave no steward any way to see whether another had already picked a proposal up. The more serious one is that the fan-out selected `where steward = true and email is not null`, so `reconcile_ledger()`'s failure notification, the mail that says the token ledger is corrupt, could reach **nobody at all** if no steward had verified a contact address. A monitoring check whose delivery is conditional on unrelated profile state is the failure mode monitoring exists to prevent. The alias always resolves.

### Auth emails (dormant)

With ORCID-only sign-in and `enable_confirmations = false`, Supabase GoTrue sends **no** auth email in normal operation — contact-email verification is handled by the application (see Authentication above), not GoTrue. The branded static templates in [supabase/templates/](supabase/templates/) and the `[auth.email.template.*]` / `[auth.email.smtp]` blocks in [supabase/config.toml](supabase/config.toml) are retained as scaffolding (and to cover any residual GoTrue-initiated mail), but are not part of the active email path. Verification and all other mail flow through the application `emails` pipeline and the `resend` function above.

## Database management

The schema is described in two places, both kept in sync:

- [supabase/schemas/](supabase/schemas/) — declarative schema files, one per table. **Authoritative.** DESIGN.md links here. RLS policies live in the same file as the table definition.
- [supabase/migrations/](supabase/migrations/) — timestamped migration history. Required for every schema change.

Workflow for a schema change:

1. Write a migration in `supabase/migrations/`.
2. Update the matching declarative file in `supabase/schemas/`.
3. Run `npm run reset` locally to rebuild the DB and regenerate `src/data/database.ts`.

`src/data/database.ts` is generated by `npm run types` (`supabase gen types typescript --local`). Never edit it by hand.

**CI enforces that `schemas/` really is authoritative** ([ci.yml](.github/workflows/ci.yml)): it applies the migrations, applies the declarative files to a shadow database, and fails on any difference. It runs `db diff --use-migra`: since CLI v3 the default pg-delta engine doesn't use `schemas/` as a baseline and reports no drift even when there is some. Without that the claim decays silently — and it had. Turning the check on for the first time found eight stale function definitions (including `send_email` and `handle_new_scholar`, still carrying pre-`20260720010000` bodies), three stale policies, an index the migrations had dropped, three missing columns, two missing constraints, four RPCs, and the `on_auth_user_created` trigger that is the only path by which a scholar row is ever created.

Most seriously, it found that **the declarative files could not be applied at all**: `assignments.sql` references `preference_levels` but `[db.migrations].schema_paths` listed it first, so the set failed on a foreign key. Nothing had ever tried. `schema_paths` is now in dependency order — a file may only reference tables declared above it — with `audit_log` and `reconciliations` last, since their triggers attach to everything above.

This is not only a documentation concern. A restore applies the schema from migrations while [RECOVERY.md](RECOVERY.md) points at `schemas/` to explain what should be there; a schema description that is wrong, or that will not load, fails exactly when someone is depending on it.

RLS is enabled on every table. RLS policies are verified by an adversarial pgTAP test suite under [supabase/tests/](supabase/tests/) — one file per table, run with `npm run test:rls` (`supabase test db`). [.github/workflows/rls.yml](.github/workflows/rls.yml) runs it on every pull request and gates the staging/production deploys ([#79](https://github.com/reciprocalreviews/reciprocalapp/issues/79)).

**Who may EXECUTE a `SECURITY DEFINER` function is its own access-control surface.** Since [20261223000000](supabase/migrations/20261223000000_tighten_grants.sql) no environment grants anything by default in `public`, matching production. PostgreSQL still lets everyone (`PUBLIC`) run a new function, so a function closed to signed-out visitors still needs `revoke execute ... from public, anon`, and any explicit grant left in a schema file still opens it. Before that migration, local, CI and staging granted `anon`, `authenticated` and `service_role` EXECUTE on every new function, and revoking from `PUBLIC` did not remove those per-role grants. So a function whose file reads

```sql
revoke execute on function public._move_tokens (...) from public;
```

with no grant after it looked owner-only and was in fact callable by anyone at `POST /rest/v1/rpc/_move_tokens` with the publishable key. This is the same trap already documented twice here for **tables** — `token_events` ("Explicitly revoked, not merely un-granted") and the `tokens` grants — appearing a third time for **functions**, where nobody had looked until #109. `public._notify_new_volunteer` is the one that got it right, revoking `from public, anon, authenticated`; its neighbours copied the comment without the third line.

It mattered. `public._move_tokens` and `public._welcome_volunteer` are `SECURITY DEFINER` and perform **no authorization of their own** — by design, because they are steps of an RPC that has already authorized the caller. Both were anon-executable. Demonstrated on a local stack before the fix: a single anonymous POST to `_move_tokens` emptied a venue's 50-token reserve and minted 950 more into a scholar's balance, with no session at all. `tokens_as_of` and `reconcile_ledger` leaked reads that RLS elsewhere deliberately closes.

Every definer function's audience is therefore set in one place, [20260831000000](supabase/migrations/20260831000000_definer_function_grants.sql), by category:

| Category                                                                                                       | Audience                 |                                                                   |
| -------------------------------------------------------------------------------------------------------------- | ------------------------ | ----------------------------------------------------------------- |
| Internal helpers (`_`-prefixed)                                                                                | owner + `service_role`   | steps of an authorized RPC, never entry points                    |
| Trigger functions                                                                                              | owner + `service_role`   | invoked by the trigger, never called directly                     |
| Operational (`reconcile_ledger`, `conservation_violations`, `tokens_as_of`, `replay_audit_log`, `site_origin`) | `service_role`           | run by crons and recovery                                         |
| Ordinary RPCs                                                                                                  | `authenticated`          | each re-implements its own authorization                          |
| `verify_email`, `currency_holder_counts`                                                                       | `anon` + `authenticated` | followed from an email before sign-in; aggregate supply is public |
| **Policy predicates**                                                                                          | `anon` + `authenticated` | **load-bearing — see below**                                      |

The policy predicates stay open on purpose. A policy expression is evaluated as the **querying** role, so that role needs EXECUTE on every function the policy calls, and the `submissions` SELECT policy is granted to `{anon, authenticated}` and calls `isAdmin` and `isPriorityZero`. Revoking those from `anon` breaks anonymous submission viewing outright. They are safe to leave open because each is a read-only predicate about the _caller's_ own relationships (`auth.uid()`, null for anon) over inputs that are publicly readable anyway.

**`supabase db diff` does not compare function ACLs**, so the drift check that guards the rest of this schema is blind here. [supabase/tests/rls/definer_grants.sql](supabase/tests/rls/definer_grants.sql) is the only guard rail: it fails if any definer function outside an explicit allowlist becomes anon-executable, and if any `_`-prefixed helper becomes reachable at all. A new definer function must be added to the migration's lists, and to that allowlist if it is meant to be callable without a session.

### Balance privacy

Balances are private ([#109](https://github.com/reciprocalreviews/reciprocalapp/issues/109), DESIGN.md). The rule is split across two layers for a reason worth keeping:

- The **`tokens` SELECT policy** answers only what a per-row test must — `scholar = auth.uid() or venue is not null`. Two column comparisons, no subqueries, no function calls. A policy is evaluated once per row and this table holds one row per token, so a reserve carrying a community's supply pays for it a quarter of a million times; anything cleverer here would undo the indexing work of `20260830000000`.
- The **audience rule** — minters, venue admins, accepted active volunteers in a top role or a role that approves another, and holders of an approved, uncompleted assignment in such a role, at a venue on that currency — lives in `public.can_see_balances(currency)` and is asked **once per call** by `public.scholar_balances`, which is `SECURITY DEFINER` and so must carry it. That is what lets the audience be as broad as it is at no per-row cost.

**Other people's balances are weekly.** `scholar_balances` counts the caller's own row live from `tokens` and reads everyone else's from `public.balance_snapshots` (currency, scholar, count, `taken_at`), so a payment can't be matched to the day it was made. `public.take_balance_snapshot()` replaces the table's contents with holdings as of Monday 00:00 UTC, read from the ledger through `tokens_as_of`, so a late run gives the same figures. Clients can neither read the table nor call the function; `supabase/seed.sql` takes a snapshot as of seeding, since seeded tokens are newer than Monday.

**No function may answer a question about someone else's live balance**, not even yes or no: repeated questions find the exact number. So the submission form's `verifyCharges` resolves every author but reads only the submitter's balance. That is all `create_submission` needs, since it moves only the submitter's tokens and leaves each co-author's charge proposed until they approve it.

`scholar_balances` filters rather than raising: a caller outside the audience still gets their own row, so a reviewer's submission page does not error merely because they may not see their peers'. The submission page hides the balance column for non-approvers **and** neutralizes `getBalance`, because `sortAssignees`/`sortOffers` order ascending by balance — leaving the column out but the ordering in would keep the row order as a balance oracle.

Charges get the same treatment. The `transactions` SELECT policy shows an author's charge only to its parties, the currency's minters and the venue's admins, so a non-admin Associate Editor saw "unknown transaction" beside an author who had paid. **`submission_charges(submissions[])`** returns only each charge's id and status, in the `submission_has_editor` shape. It answers per submission whoever the submission page shows its authors to: an author, a venue admin, the priority-0 editor, and an approved assignee none of whose roles there hide the authors. Both the submission page and the submissions list read it, and [submission_charges_rls.sql](supabase/tests/rls/submission_charges_rls.sql) pins the audience.

### Authorship privacy

Who wrote a submission is private ([#254](https://github.com/reciprocalreviews/reciprocalapp/issues/254), DESIGN.md). The submissions SELECT policy has to admit a venue's volunteers and reviewers to the row, so they can decide what to review, and row-level security cannot hide a column. The interface hid the author list by role (`roles.anonymous_authors`), but the database sent it to every reader of the row, and the scholar profile asked "what did this scholar write?" for every visitor. So privacy is enforced by **column**:

- **Column grants.** As with UPDATE, the table-level SELECT on `submissions` is revoked from `anon` and `authenticated`, and every column but `authors`, `payments` and `transactions` is granted back ([20261220000000](supabase/migrations/20261220000000_submission_authors_private.sql)). Selecting one of those three, filtering by one, or selecting `*` is a permission error (42501), so the crafted query is refused, not filtered. Policies may still read them: privilege checks apply to the query's columns, not to a policy's. The same is done to `thanks.author`, because a note's author is the submission's author and its recipients include anonymous reviewers.
- **One rule for who may read them.** `can_see_submission_authors(submission)`: an author, a venue admin, an accepted holder of the venue's top-priority role (who staffs and closes its submissions, and holds the manuscript ID that leads to the authors anyway), or an approved assignee none of whose roles on it set `anonymous_authors`. `submission_authors(submissions[])` returns the three columns only for those submissions; `my_submissions()` returns the caller's own rows whole; `my_thanks(submission)` returns the ids of the caller's own notes. All are `SECURITY DEFINER`, revoked from `anon`, and covered by [submission_authors_rls.sql](supabase/tests/rls/submission_authors_rls.sql). `submission_charges` keeps its own, slightly narrower gate (a seated editor rather than any top-role holder).
- **The client.** `SupabaseCRUD` selects `SUBMISSION_COLUMNS` rather than `*`, including in embeds, and `withAuthors` fills the three columns in from `submission_authors`, leaving them **empty** where the viewer may not see them. Empty already read as "not an author" everywhere it is tested; the submission page shows a hidden list as anonymized rather than as "no authors". Reads that filtered by `authors` for the signed-in scholar (the profile, prior submissions, venue participation) use `my_submissions`. Thanks rows arrive without `author` and with `mine`, from `my_thanks`.

What this does **not** cover: the `transactions` SELECT policy shows an author's charge, and its purpose naming the manuscript ID, to the currency's minters. That is the ledger's oversight design (Balance privacy, above), and a minter who also reviews at the venue can still read it.

**Payments are hidden from recused minters and admins.** `transactions.submission` ([20261226010000](supabase/migrations/20261226010000_payments_hidden_from_recused.sql)) records the submission a charge or payment is about. `create_submission` sets it on charges, and `complete_assignment` and `_finish_submission` on reviewer and editor pay. It is not client-settable, because the table's INSERT and UPDATE column allowlists omit it, and its foreign key lives in `submissions.sql`, which loads after `transactions.sql`. `public.transaction_hidden(submission, to_scholar)` is true when the caller is recused on the submission (`is_recused`) and the recipient is not one of its authors; the minter and venue-admin branches of the SELECT policy exclude those rows, and the creator, giver and receiver branches do not ask. Shortfall mints stay unlinked, because a minter must be able to approve them, and so do refunds, which go to authors. Existing payments were linked through the audit log, by matching each payment's insert to the assignment completed under the same `xid`. [transactions_recusal_rls.sql](supabase/tests/rls/transactions_recusal_rls.sql) pins the cases.

**A predicate helper used in a policy must be declared `STABLE`.** `isAdmin`, `isSteward`, `isMinter`, `isPriorityZero`, `isAssigned`, `isAuthor`, `isConflicted`, `is_recused`, `can_see_conflicts`, `isInApproverChain`, `isRoleApproverVolunteer`, `can_approve_assignment` and `can_claim_editor_role` were all declared `LANGUAGE sql SECURITY DEFINER` with no volatility marker — which means `VOLATILE`, the default. Postgres will not hoist, cache or fold a `VOLATILE` function, so each was re-executed **for every row** the policy was checked against, and several run a query of their own to answer (`isPriorityZero` joins two tables). `isSteward()` shows the cost most plainly because it takes no arguments at all and so has nothing to vary on: as `VOLATILE` the planner still called it once per row — ~57ms over 20,000 rows, against 0.4ms once it is hoisted to a single call. All eleven were marked `STABLE` in [20260830020000](supabase/migrations/20260830020000_stable_rls_helpers.sql); `submission_has_editor` and `venue_submission_editors` already were, so this is the rest of the family catching up rather than a new claim. (`isInApproverChain` and `isRoleApproverVolunteer` were later dropped outright — see the next section — so nine of them remain.) Nothing about their behaviour changes: `STABLE` promises only that a function returns the same answer for the same arguments within one statement, which is what a policy predicate must already do to be coherent.

`STABLE` is necessary but not always sufficient, which `can_see_volunteer` ([20260914010000](supabase/migrations/20260914010000_volunteer_visibility.sql)) is the standing example of. The planner will not inline a function that is `SECURITY DEFINER` **and** carries a `SET` clause — that one is both — and its argument is the row's own id, so there is nothing constant for `STABLE` to fold. Every row costs a real call. The fix is not to weaken the function but to stop reaching it: the policy tests `invited`, `priority` and `volunteer_visibility = 'all'` **inline**, reading `public.roles`, which is world-readable and so discloses nothing, and calls the function only for rows in a restricted role. A venue that has not opted in pays one primary-key lookup instead. When a policy predicate must take a per-row argument, put its cheap cases in the policy and keep the function as the complete rule behind them.

A known cost that this does **not** fix: the `transactions` SELECT policy's minter and venue-admin branches are correlated subqueries against the `currencies.minters` and `venues.admins` **array columns**, keyed on the row's own columns, so they cannot be hoisted and are evaluated per row — `EXPLAIN` on a venue admin's transaction list shows the subplans looping once per candidate row, and the six-way `OR` defeats the partial indexes besides. The root cause is the array columns themselves; making those branches indexable means normalizing `admins`/`minters` into join tables, which touches authorization everywhere and is its own piece of work. In the meantime the paginated lists ask for `{ count: 'exact' }` on the **first page only** — the total is displayed and drives the "load more" stop condition, so it must stay exact, but it was being recomputed on every page, making each "load more" pay for the page twice.

### Currency health

The currency page's health section and the monthly minter digest read four aggregates in [supabase/schemas/currency_health.sql](supabase/schemas/currency_health.sql) ([20261130000000](supabase/migrations/20261130000000_currency_health.sql)): `currency_health` (supply, circulating, reserve, dormant, and the spread of balances), `currency_flows` (approved movements per month), `currency_reserves` (each paying venue's reserve against what it owes), and `currency_reciprocity`. All four are `SECURITY DEFINER`, granted to `authenticated` and revoked from `anon`, and return only counts, sums and buckets, never a scholar's balance — that is what lets them be public while #109 keeps balances private. They are computed in SQL because the ledger is one row per token and list reads stop at 1000.

- **One set of definitions.** "Active scholars" (active, accepted volunteers at the currency's paying venues), the "unit" (median positive submission cost) and the 180-day dormancy rule live in `private.currency_*` helpers, and the page's alerts and the digest's alerts come from the same pure module, [supabase/functions/\_shared/currencyHealth.ts](supabase/functions/_shared/currencyHealth.ts), re-exported to the app from `src/lib/data/currencyHealth.ts` as the template registry is. The page and the email cannot disagree about what is wrong.
- **The privacy floor.** `distribution`, `dormant` and `currency_reciprocity` are null below `private.currency_privacy_floor()` (10) active scholars; in a community of three a histogram is a list of balances, and one lapsed holder's dormant tokens are their balance. `currency_health` returns the floor itself, so the page reads it rather than keeping a copy. Supply, reserves and flows are not floored, since reserves are already readable by any signed-in scholar and flows can be read off their changes.
- **Scale.** `currency_reciprocity` totals the ledger once, grouped by scholar, rather than scanning it per active scholar. Months and the 90-day trend date transactions by `created_at`, not approval time, which only `audit_log` holds.
- **Welcomes are told from pay by their purpose.** The ledger records no kind, so `private.flow_class` infers one from a transaction's shape, and separates a welcome grant from a payout by the `'Welcome tokens for '` prefix all three callers of `_welcome_volunteer` pass. A new caller must keep the prefix (the comment above `_welcome_volunteer` says so), and a gift whose free-text purpose happened to match would be miscounted. A structured `kind` column would remove the guess.
- **The target band** is `currencies.target_min`/`target_max`, whole submissions with `1 <= min < max <= 5` enforced by `currencies_target_check`; minters write it through the existing currency update policy.
- **The digest** follows the volunteering digest's shape at minter scale: `currency_digest_candidates()` (service role) returns one row per (currency, minter) not yet stamped this month, `remind` words it with `digestArgs`, and `queue_currency_digest` re-checks the minter, address and `CurrencyDigest` preference under an advisory lock and stamps `currency_digests`. Minters are few, so one read covers everyone and there is no paging. Each currency's figures are computed once and joined to its minters. It fetches four months of flows and `digestArgs` drops the one just begun, since the digest goes out on the 1st.
- **Largest holders** ([#70](https://github.com/reciprocalreviews/reciprocalapp/issues/70)). `currency_largest_holders` raises for anyone but the currency's minters (rather than returning nothing, which would hide a broken check), and the page only calls it for them. It reads `balance_snapshots`, and caps the last-activity date at the snapshot's `taken_at`, since a live date would leak the timing the snapshot hides. `request_token_return` follows `queue_call_for_volunteers`: the minter must have a verified address because Reply-To is resolved to it (`hint = 'unverified'`), the note is capped at 1000 characters, and an advisory lock plus `token_return_requests` limit each holder to one request per currency every 90 days. It returns 0 rather than raising when the limit or a missing address stops it, so the banner can say so. **The mint cap** lives in `mint_tokens` (RR029 above 20, `MintMaximum` on the client); `approve_transaction`'s shortfall and bulk-import mints are deliberately uncapped. `returnRequest` in `currencyHealth.ts` mirrors those rules so the button can say why it is disabled.

### Exchange rates

Rates and conversion ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34)) live in [supabase/schemas/exchanges.sql](supabase/schemas/exchanges.sql) (the table) and [supabase/schemas/exchange_functions.sql](supabase/schemas/exchange_functions.sql) (the functions, in a later file because they read `transactions` and `emails`), from [20261221000000](supabase/migrations/20261221000000_exchange_rates.sql). Mergers ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)) will reuse the table: `kind` is `rate` or `merger`, and `_settle_exchange` refuses a merger for now.

- **Nothing is written by a client.** `exchanges` is readable by everyone and has deny policies and no write grants; every change goes through a `SECURITY DEFINER` function. Rows are few and are on the realtime publication, so minters deciding in different browsers see each other's approvals.
- **One row per agreement, and its status is its life.** `proposed` becomes `active`, `declined` or `withdrawn`; `active` becomes `ended` or `replaced`. Two partial unique indexes hold the rules: one active rate per pair and direction, and one open proposal per pair, direction and kind (`RR038`).
- **Unanimity is tested against who mints now.** `approvers` is an array, and `_settle_exchange` activates a proposal when it covers every current minter of both currencies (`_exchange_minters`). It runs after `propose_exchange` and `approve_exchange`, and from the `currencies_settle_exchanges` trigger when a currency's minters change. Activating marks the rate it supersedes `replaced` in the same statement. `decline_exchange`, `withdraw_exchange` and `end_exchange` raise `RR039` or `RR041` when the row is no longer in the state they act on.
- **Conversion is a burn and a mint, never an update.** `convert_tokens(exchange, bundles)` locks enough of the caller's tokens in the source currency, deletes them under a transaction with no recipient, and inserts the new ones under a second transaction with no source, both approved and both carrying `transactions.exchange`. It refuses more than 100 tokens on either side (`RR040`), a rate that is not active (`RR041`), too few tokens (`RR003`), and a currency that is merged or merging. See **Burns** under [reconcile_ledger](#reconcile_ledger) for why the ledger checks accept this.
- **The arithmetic is shared.** [supabase/functions/\_shared/exchange.ts](supabase/functions/_shared/exchange.ts), re-exported from `src/lib/data/exchange.ts`, holds the bounds, bundle arithmetic and the planner's parity rate, as `currencyHealth.ts` does for health; the SQL enforces the same bounds.
- **Email.** `_notify_exchange` queues one row per other minter with one argument shape for all five events, and skips `notification_allowed` because none is optional. `queue_exchange_reminders()` (service role only) stamps `exchanges.reminded` and queues `ExchangePending` for minters who have not approved a proposal open seven days; the daily `remind` function calls it, so there is no new cron job.
- **Health.** `currency_flows` returns `converted_in` and `converted_out`, classified by `transactions.exchange`, and `exchange_volumes(currency)` gives the 90-day total per rate for the Exchange page.

**Mergers** ([#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35), [20261222000000](supabase/migrations/20261222000000_currency_mergers.sql)) are rows of the same table with `kind = 'merger'`, proposed by `propose_merger` and approved, declined and withdrawn by the same functions as a rate; `propose_exchange` and `propose_merger` are wrappers around `_propose_exchange`.

- **Settling starts it.** When `_settle_exchange` finds a merger unanimous it sets the row to `merging` and `currencies.merging` on the retired currency, which `_require_live_currency` refuses (RR035), and raises RR042 if another merger involving either currency is under way. Emails use the exchange events with `Exchange` replaced by `Merger`, and there is no approved email, only `MergerComplete`.
- **Tokens are replaced in batches that need no progress table.** `_merge_step(exchange, budget)` walks the holders that still have tokens, scholars and venue reserves alike, and for each writes a burn and a mint as `convert_tokens` does. A holder taken in part is taken in whole bundles of `amount_from`; only a holder's final remainder is rounded up (`_rescale`), so the result is the same however the batches fall. The approving call runs one small step.
- **`continue_mergers()`**, service role only, is run every minute by the `continue-mergers` cron job. It repeats `_merge_step` for up to 30 seconds and then calls `_finish_merger`; a 500,000-token currency took one run locally.
- **`_finish_merger` closes it in one transaction.** It sets `app.merger`, the only thing that lets `venue_currency_is_fixed` allow a venue's currency to change and `transactions_immutable` allow a proposed transaction's size to change. It then moves each venue and rescales `submission_types.submission_cost`, `compensation.amount` and `venues.welcome_amount`, re-prices proposed transactions and the `submissions.payments` entries they belong to, ends or withdraws the retired currency's other exchanges, sets `merged_into` and `merged_at`, and unions the minters. `MergerPrices` lists only prices that changed; `MergerBalance` is derived from the merger's own transactions.
- **History stays where it happened.** Decided transactions keep the retired currency. `_live_currency` follows `merged_into` and `_live_amount` rescales along the way, which is how `refund_submissions` pays back a pre-merger charge and `approve_venue_proposal` handles a proposal naming a merged currency.
- **`merger_preview(from, to, amount_from, amount_to)`**, for minters of either currency, returns untyped JSON that `parseMergerPreview` in the shared exchange module checks; `rescale` there mirrors `_rescale`. Transaction lists embed `exchanges(kind)` to word a merger's rows apart from a conversion's.

**The Currencies page** (`/currencies`) lists live currencies, their open venues and every active rate from reads that already existed (`getCurrencies`, `getVenues`, `getActiveExchanges`, and `getCurrencyHolderCounts` once per live currency). It is outside the `/currency/` area, so the root layout draws the site bar for it, and `currencyBar` links to it.

### Submission completion

Submission completion is a guarded action implemented by the `mark_submission_done(submission_id, payment_template, mint_template)` RPC ([supabase/migrations/20260517000000_mark_submission_done.sql](supabase/migrations/20260517000000_mark_submission_done.sql)). It authorizes only priority-0 editors of the submission, validates that every approved non-editor assignment is already completed, and — in one atomic action — compensates every uncompleted priority-0 assignment, flips `submissions.status` to `done`, and stamps `submissions.completed_at`. If the venue cannot cover the total editor payout, it records a single proposed mint sized to the shortfall and returns without changing status; if there are pending non-editor assignments, it returns the blocker list without changing anything.

**`close_submission(submission_id, pay[], remove[], payment_template, mint_template)`** ([20261103000000](supabase/migrations/20261103000000_close_submission.sql)) settles those blockers first, so an editor can close without waiting on each reviewer's request. `pay` and `remove` must together be exactly the blocker set, with no overlap, so a stale page cannot close over an assignment it never showed. The reserve is checked against the whole payout (paid seats plus editors) before anything moves: if short, it proposes one mint for the shortfall and pays nobody. Otherwise it deletes each `remove` row, calls `complete_assignment` for each `pay` row and then `mark_submission_done`, all in one transaction, so authorization, `app.txn` attribution and the status flip keep one definition each; anything but success from those raises and rolls the close back. It returns the combined payouts and the removed `(scholar, role)` pairs, from which `SupabaseCRUD` sends `WorkCompensated` and the consequential `AssignmentClosedUnpaid`. The decision-letter snippet reaches it through `/submissions?close=<externalid>`, which the submissions load redirects to `/submission/<id>?close` when exactly one visible submission matches.

**Bulk actions** on the submissions list ([20261212000000](supabase/migrations/20261212000000_bulk_submission_actions.sql)) are three definer RPCs that each take `(venue, submission ids[], …)`, admit `isAdmin` or `isPriorityZero` through the internal `_authorize_bulk_submissions`, and return one `{ submission, externalid, verdict }` row per distinct id, skipping rows at another venue, rows the caller wrote or is conflicted on, and rows the action does not apply to. **`close_submissions(…, pay_editors, payment_template, mint_template)`** does not require a seat on each submission, since a backlog arrives with nobody seated. It removes every approved, uncompleted non-editor seat (and, without `pay_editors`, the editor seats too), checks the reserve once for the whole batch, proposing one mint and closing nothing if short, then finishes each row through **`_finish_submission`**. That internal helper is the payout-and-flip tail `mark_submission_done` used to hold, so the single and bulk closes pay editors through one definition; `mark_submission_done` keeps its own authorization and blocker check and calls it. **`set_submissions_open_to_volunteers`** writes `offers_closed` on rows under review, and **`delete_submissions`** refuses any row with a non-declined author charge or a completed assignment, deleting its `conflicts` explicitly because that foreign key does not cascade. The page acts on the selected rows that are still shown ([bulkSubmissions.ts](src/lib/data/bulkSubmissions.ts)), and `SupabaseCRUD.closeSubmissions` sends each closed row the same notices `close_submission` does and returns the editors paid and seats removed, so the result can say so. The two assign actions need no RPC of their own: assigning chosen editors goes through `assign_submissions`, and assigning someone in a role calls `createAssignment` once per selected row the caller can approve. The search box feeds both filters: [searchQuery.ts](src/lib/data/searchQuery.ts) reads it as an ID list when it has two or more entries that each contain a digit (so "Ko, Amy" stays a text search), and `sortSubmissions`' `statusOnly` keeps "all except these" to the Active/Done choice while "only these" looks at both.

**`refund_submissions(venue, ids[], purpose_template)`** ([20261217000000](supabase/migrations/20261217000000_refund_and_shared_pay.sql)) is a fourth bulk RPC on the same authorization and row shape. It skips a row with a completed assignment (`paid`: tokens have already left for work) or whose approved charges the reserve cannot cover, per currency (`short`, which changes nothing). Otherwise it moves each approved charge back from the reserve to its author through `_move_tokens`, as an approved transaction of its own with `app.txn` set; declines each proposed charge with the caller as `decliner`; inserts a `SubmissionRefunded` email for every author charged straight into `emails` (not optional, so no `notification_allowed` check); and deletes the row and its conflicts as `delete_submissions` does (`refunded`). It returns only payments whose `from_scholar` is one of the submission's authors, to this venue, whatever `transactions` lists; and since [20261218000000](supabase/migrations/20261218000000_release_audit_fixes.sql) clients cannot write `authors`, `payments` or `transactions` at all, because a writable list let an editor aim a refund at someone else's payment. Each submission settles in its own subtransaction (`begin … exception when sqlstate 'RR003'`): the up-front check counts the reserve, but `_move_tokens` skips tokens another payment has locked, so one can still come up short, and then only that submission is undone and marked `short`. The submission page's button calls it with one id, without `handle()`'s reload, since the submission is gone.

`scholar_tasks` reuses that same blocker definition — approved, uncompleted, priority > 0 — as its test for whether a submission is ready for its editor to close, so the profile's task list and this button cannot disagree about which papers can be finished.

To enforce this gate, the table-level UPDATE grant is removed from the `authenticated` role and re-granted only on the editable columns — omitting `status` and `completed_at`. (A column-level `REVOKE` alone is a no-op while a table-wide `GRANT ALL` confers UPDATE on every column, so the grant must be narrowed, not merely revoked.) The RPC is `SECURITY DEFINER`, so it is the only path that can write these columns. The result: **done is terminal** — once set there is no API path to revert it, by design.

Authors' corrections ride on the same narrowed grant ([20261215000000](supabase/migrations/20261215000000_submission_corrections.sql)), which leaves out `venue` (so a submission can never move to another venue) and includes `note` (missing before, so note edits were refused). The `authors and editors can update submissions` policy still admits authors; the column rules live in the BEFORE UPDATE trigger `enforce_submission_author_edits`, which compares the caller against the submission's seated priority-0 editor. Anyone else may not change `submission_type`, nor anything at all once `status = 'done'` (`RR032`, SubmissionLocked), and for everyone a changed `previous` must be another submission at the same venue. An AFTER UPDATE OF `externalid` trigger, `notify_submission_id_change` (`SECURITY DEFINER`, execute revoked), queues `SubmissionIDChanged` for each seated editor other than the caller, subject to `notification_allowed`.

**The payers lock what they pay.** `complete_assignment` reads its assignment, and `mark_submission_done`, `close_submission`, `_finish_submission` and `pay_missed_work` read the submission, `for update` ([20261218000000](supabase/migrations/20261218000000_release_audit_fixes.sql)). A double click, or a bulk close racing the editor's Mark done, then runs one after the other and the second finds the work paid or the submission done, instead of both paying.

Every payout and payout total is sized by **`_assignment_pay(assignment)`** (same migration), an internal definer function: the role's amount for the submission's type, or null if none is set. `complete_assignment` (and so `pay_missed_work`), `_finish_submission`, the reserve totals in `close_submission` and `close_submissions`, and `currency_reserves`' owed figure all call it instead of joining `compensation`, so they cannot disagree. When `roles.shares_compensation` is set, it divides the amount among the role's approved holders on the submission, paid or not, ranked by assignment id, a random v4 UUID that acts as a stable coin toss: each gets `amount / n` and the first `amount % n` get one more token. A draw at payment time would be just as fair on one submission but would let separately paid holders disagree, paying out more or less than the amount. It is evaluated when each holder is paid, so a holder paid before a co-holder was seated keeps a full payment. It is `_assignment_pay_excluding(assignment, '{}')`; `close_submission` sizes its reserve check with the seats it is removing excluded, since they are gone before anyone is paid and in a sharing role would otherwise take a share. The submission page's missed-work preview uses `newShare`, which shows the seat a scholar already holds exactly, and otherwise a one-token range when the coin toss is still to come. The submission page mirrors it in [compensationShare.ts](src/lib/data/compensationShare.ts) to show each holder's share.

Work missed when a submission was closed is paid through **`pay_missed_work(submission, role, scholar, templates)`** ([20261216000000](supabase/migrations/20261216000000_pay_missed_work.sql)), a definer RPC that works only on a done submission (`RR033` otherwise) and only for a caller who passes `can_approve_assignment`. It refuses an editor role (`RR023`, editors are paid by marking done), an author or a conflicted scholar (`RR033`), and work already paid (`RR021`). An existing unpaid row for the scholar and role is approved and paid rather than duplicated; otherwise an approved, non-offer row is inserted. It ends by returning `complete_assignment`, so the reserve check, the proposed mint on a shortfall and the payout are the one code path, and on a shortfall the row is left approved and unpaid for Complete. The client sends only `WorkCompensated`, never `AssignmentApproved`.

The same narrowing now also denies DELETE on `venues`, `currencies`, and `submissions` — policy plus a table-level `revoke delete`, matching the `tokens` treatment. Each previously granted deletion to stewards/admins/minters, and each was unreachable: no UI calls them and `CRUD` declares no method for them, so the only way to exercise one was a hand-written PostgREST request. What they permitted was not small. Deleting a venue cascades through its roles to every volunteer, assignment, and compensation row, plus preference levels and thanks; only the money tables' plain (non-cascading) foreign keys stood in the way, which is protection by accident rather than by design. `service_role` keeps its grant, so recovery work at a psql prompt is unaffected.

`volunteers` received the same treatment, and there the dormant path was not merely untidy. A volunteer row is what stops a venue's welcome grant being made twice: `create_volunteer` and `accept_role_invite` size the grant by counting the scholar's existing rows at the role's venue, and `volunteers.active` exists so that unvolunteering keeps the record. DELETE was granted to venue admins and the volunteering scholar and called by nothing — no UI, no `CRUD` method, no RPC — so deleting your own row and volunteering again minted the welcome amount a second time. UPDATE was open the same way for a different reason: the policy authorized the row and said nothing about columns, and its `USING` expression named `scholarid` but never `roleid`, so a scholar could repoint their row to a role at another venue and reset the count without deleting anything. (Reassigning it to another `scholarid` was already refused — Postgres applies a policy's `USING` expression as its `WITH CHECK` when none is given.) The table UPDATE is now revoked and re-granted on `active`, `expertise`, and `papers` only; `accepted` is left out because `accept_role_invite` is what settles the grant, and it is `SECURITY DEFINER`, so the revoke does not reach it.

That policy family gained its **read** boundary in [20260914010000](supabase/migrations/20260914010000_volunteer_visibility.sql), and it is the one place `volunteers` had none: SELECT was `using (true)` for `authenticated` **and** `anon`, so every volunteer at every venue — name, expertise, paper cap, and through the roster page's embed their email and ORCID — was readable by anyone at all. A venue's roster is published at `/venue/<venue>/volunteers`, and that listing is a credential: roles can be accumulated across venues and displayed without anything having been contributed, which is a reward the platform was handing out for signing up. `roles.volunteer_visibility` (`all` | `completed` | `none`, defaulting to `all`, so nothing changes until an admin opts in) lets a venue say who the roster is for.

Four things get past the setting, and the first is load-bearing rather than courteous: **your own record**. The `submissions` SELECT policy and the `assignments` INSERT policy each read `public.volunteers` _inline_, and an inline read in a policy is gated by that table's policy — this one — so without a `scholarid = auth.uid()` branch a restricted role would stop its own volunteers volunteering and reading the venue's submissions. [volunteers_rls.sql](supabase/tests/rls/volunteers_rls.sql) asserts both, and both fail if the branch is removed. The other three are **invite-only roles** and the **priority-0 role**, each status nobody can award themselves, and **whoever staffs the role**. Exempting priority 0 also repairs something quieter: `emailEditorsOf` resolves the editor mailing list by reading this table with the **caller's** session, discards the error, and treats an empty read as nobody to mail — and its callers include authors, volunteers and reviewers. Moving that fan-out server-side, the way `queue_call_for_volunteers` already resolves its recipients, is the better fix and is not done here.

The predicate is **`can_see_volunteer(_volunteer uuid)`**, keyed on the row id rather than the `(roleid, scholarid)` pair it reads like it wants, and that is a security property rather than a style choice. It is granted to `anon` because a policy expression is evaluated as the querying role; `public.scholars` is world-readable; and under the `completed` tier the pair form would answer, for any scholar id an anonymous caller cared to try, whether that scholar has finished work at the venue — reconstructing exactly the reviewing activity `token_events` and `tokens_as_of` are kept from `anon` to protect. Keyed on the row id, the answer concerns a row whose id the caller already holds, and holding it they could have selected the row instead. The `completed` tier joins `assignments` through `roles` rather than reading `assignments.venue`: both columns carry a foreign key, but `venue` is a denormalized copy the client supplies and nothing constrains it to agree with the venue of `assignments.role`.

Hiding a roster must not hide its **size**. The role card badge, the venue's dashboard tile and the roster page's headings all counted the rows they had, which under a filtering policy means every reader is shown a different number and a venue loses the recruiting signal along with the names. **`venue_volunteer_counts(venue)`** answers the count and nothing else — no name, no membership — which is the `submission_has_editor` and `currency_holder_counts` shape, and is why both new functions are allowlisted in [definer_grants.sql](supabase/tests/rls/definer_grants.sql).

The same pattern makes `transactions` an immutable record, on both sides of a row's life. The table-level UPDATE is revoked and re-granted only on `status`, `tokens`, and the decline fields, locking the identity columns. INSERT is narrowed the same way — re-granted only on the columns a caller may legitimately supply, omitting `id`, `created_at`, and `seq` — so a client can propose a transaction but cannot choose its identity, backdate it, or pick its place in the order. DELETE is denied outright: the policy named `"transactions cannot be deleted"` previously had a `USING` clause that in fact _granted_ deletion to any minter of the currency, so a minter could erase approved transfer history while the tokens those rows described stayed put, leaving tokens with no account of how they got where they are.

Column grants cannot express a rule that depends on the row's _current_ state, and two such rules matter, so a `BEFORE UPDATE` trigger carries them ([20260808030000](supabase/migrations/20260808030000_transactions_immutable.sql), error code `RR005`):

- **A decision is final.** `status`, `tokens`, `decliner` and `decline_reason` are writable because a proposed transaction has to become approved or declined — and nothing stopped that happening twice. An approved transfer, tokens already moved and recorded in `token_events`, could be flipped to `declined` afterwards, leaving the ledger saying value moved and the transaction saying it was refused.
- **The amount cannot be resized.** There is no amount column; the amount _is_ `cardinality(tokens)`. Since `tokens` is writable, the amount was writable: a proposed row carrying N placeholders could be approved with a different number of real ids. Every legitimate path already preserved the count — `approve_transaction` sizes its work from `cardinality(_txn.tokens)` — so this makes a habit into a rule. Filling placeholders in at the same count remains allowed, since that is what approval is.

A trigger rather than a policy or a grant, because those decide by _who_ is asking while this decides by what the row already is, and it must bind the `SECURITY DEFINER` RPCs and anyone at a psql prompt equally. A restore is unaffected: data loads under `session_replication_role = replica`, so historical rows are not judged against rules they predate.

`seq` is a `bigint` from a sequence, and it is what makes the order of history well-defined. `created_at` defaults to `now()`, which is transaction _start_ time, so every row a single RPC writes carries an identical timestamp — `create_submission` inserts one charge per author that way. Sorting on `created_at` alone therefore leaves ties the planner may break differently per query, and a `LIMIT`/`OFFSET` over an unstable sort can return one row on two pages while skipping another; the three paginated transaction lists all end their sort `created_at desc, seq desc` for this reason. They **lead** it with `status asc`, which puts proposed transactions on the first page whatever their date — ordering by date alone buried a proposal nobody had answered behind however many pages of settled history had accumulated since, with nothing on screen to say it was there. Ascending is proposed → approved → declined because PostgreSQL orders an enum by the position its labels were _declared_ in, not alphabetically, and `transaction_status` was created as `('proposed', 'approved', 'canceled')` with the third later renamed; nothing in the TypeScript can see that, so [supabase/tests/invariants/transaction_status_order.sql](supabase/tests/invariants/transaction_status_order.sql) asserts it — a label added ahead of `proposed` would silently invert every transaction list on the platform. Note that a sequence gives _insertion_ order rather than _commit_ order, so anything treating `seq` as a replication watermark should compare against `pg_snapshot_xmin(pg_current_snapshot())` instead of assuming `max(seq)` is final.

Per-editor compensation amounts come from `compensation(role, submission_type)`; multi-editor submissions are supported and all priority-0 editor assignments are paid in the same transaction. The RPC returns a structured JSONB result (`completed | blocked | insufficient`) that the application layer narrows with a runtime type guard before dispatching `WorkCompensated` emails (per-recipient, surfaced as notification banners via the `handle()` feedback channel, and collapsed into one banner when there are more than a few — see Data access).

### One rule: approving an assignment

**`can_approve_assignment(submission, role)`** ([20260816010000](supabase/migrations/20260816010000_can_approve_assignment.sql)) is the approval rule, and since [20260913000000](supabase/migrations/20260913000000_approver_is_submission_scoped.sql) it is the only one: a venue admin, or the holder of an **approved assignment on this submission** for either the venue's priority-0 role or the role that approves the one in question. `complete_assignment` calls it, as do the `assignments` SELECT, UPDATE and INSERT policies and — by its absence, see below — the `submissions` SELECT policy. [src/lib/data/canApproveAssignment.ts](src/lib/data/canApproveAssignment.ts) is the UI-gating mirror; the two are pinned to the same table of cases by [canApproveAssignment.unit.ts](src/lib/data/canApproveAssignment.unit.ts) and by the `create_submission`/`complete_assignment` cases in [atomic_crud_rpc.sql](supabase/tests/rpc/atomic_crud_rpc.sql).

**Recusal is the rule's first test.** `public.is_recused(submission)` ([20261226000000](supabase/migrations/20261226000000_authors_count_as_conflicted.sql)) is true when the caller wrote the submission or declared a conflict on it, and `can_approve_assignment` returns false for anyone it is true for, so every policy and function built on the rule inherits it. The places that do not go through the rule check it themselves: `can_claim_editor_role`, `mark_submission_done`, `close_submission`, and the top-role branch of the `unmatched_assignments` policies and `match_assignments`. Owner-only `_is_recused(submission, scholar)` asks the same about any scholar, for the recipient lists in `offer_notice_recipients`, `request_compensation`, `_notify_unmatched_name_joined` and `queue_email`. The `conflicts` SELECT policy is the declarer's own row or `can_see_conflicts(submission)`: an unrecused admin, top-role volunteer, or scholar seated there in an approving role. An admin's insert, update and delete on `conflicts` also require not being recused. `queue_email` takes an optional `_submission` for staff notices about one submission (`emailEditorsOf` passes it) and drops recused recipients; mail addressed to authors passes none. The `emails` SELECT policy is the sender and recipient only: a venue's admins no longer read its log, which named who was assigned and paid. Both TypeScript mirrors take a `recused` argument, and [recusal_rls.sql](supabase/tests/rls/recusal_rls.sql) pins the cases.

It used to have two rivals. **`isRoleApproverVolunteer(role)`** (formerly `isApprover`) asked something else entirely — is the caller an **accepted volunteer** on the role that approves this one, _anywhere in the venue_? — and **`isInApproverChain(role)`** asked the same question recursively, walking `roles.approver` upward. Both read `volunteers`, took no submission, and had no admin or priority-0 branch. Between them they were the `USING` clause of the `assignments` SELECT and UPDATE policies, the `WITH CHECK` of its INSERT policy, and one branch of the `submissions` SELECT policy.

Both of those, along with `isPriorityZero`, `mark_submission_done` and the submissions author-list lock, key on **priority 0**. `roles.priority` therefore carries authority, not just presentation, and the invariant that makes it meaningful is that a venue has exactly one role at priority 0. Nothing used to establish that invariant: the column defaults to `0` and roles were created with a plain insert, so every role a venue admin added arrived at priority 0 and silently made its accepted volunteers editors — visible in the UI only as several role cards each claiming to be the venue's highest priority. **`create_role(venue, name, description)`** ([20260828030000](supabase/migrations/20260828030000_role_priority.sql)) is what establishes it: it takes an advisory lock on the venue and inserts at `max(priority) + 1`, so a venue's first role — the Editor that proposal approval creates — still lands at 0 and every later one goes to the bottom. Unusually among the RPCs here it is `security invoker` rather than `security definer`, precisely because it needs no authorization logic of its own: the existing "only admins can create venue roles" policy applies to the insert unchanged, which [create_role_rpc.sql](supabase/tests/rpc/create_role_rpc.sql) asserts by checking that a non-admin caller still gets 42501. The same migration renumbers venues that already had ties. Reordering remains the admin-facing way to move that authority, via the ↑/↓ controls that renumber the venue densely.

Unifying them was a permissions change rather than a refactor, and this file used to argue against it: narrowing the venue-wide rule, it said, "would silently revoke UPDATE from every AE approving an offer, breaking volunteering." That was wrong, and the mistake is worth keeping on the record because it is the assumption that produced the bug. An AE approving an offer is an AE **seated on that submission**, and `can_approve_assignment` admits exactly that person; the case the old reasoning was protecting — an approver acting on a submission they hold no assignment on — is one the UI never offered, because `canApproveAssignment` has always been submission-scoped. What the venue-wide rule actually bought was reach: at a venue whose Reviewer role is approved by an Associate Editor role, `isRoleApproverVolunteer(Reviewer)` is unconditionally true for **every** accepted AE volunteer, on every submission. So one branch of the `submissions` SELECT policy exposed any submission carrying a reviewer assignment to all of them, the `assignments` policies exposed those reviewers' identities at a venue running anonymous review, and the UPDATE policy let any of them approve or unassign reviewers on papers they had no role on — writes the UI hid and the database allowed.

[20260913000000](supabase/migrations/20260913000000_approver_is_submission_scoped.sql) therefore points all four policies at `can_approve_assignment` and drops both venue-wide helpers, so the superseded rule cannot be reached for again. The `submissions` SELECT branch is dropped rather than rewritten: every case `can_approve_assignment` would admit is already covered by that policy's `isAdmin` and approved-assignment branches. Read access narrows for nobody who could act. Write access narrows deliberately in two places (approving on a submission you are not seated on; seating someone where you hold only a subordinate role) and **widens** in one — a submission's editor may now seat and approve any role on it without also volunteering in the approving role, which is what the priority-0 branch of `can_approve_assignment` already said they could do. The regression cases live in [submissions_rls.sql](supabase/tests/rls/submissions_rls.sql) and [assignments_rls.sql](supabase/tests/rls/assignments_rls.sql); each fails against the old policies.

The venue-wide test returns in exactly **one** place, and deliberately: the `volunteers` SELECT policy ([20260914010000](supabase/migrations/20260914010000_volunteer_visibility.sql)) admits the holder of a role's `approver`, venue-wide, to that role's roster. It is the same predicate `isRoleApproverVolunteer` was, and it is not the same grant. What was removed was the authority to **act** — to see a submission, approve an assignment on it, or seat someone — on papers the approver held no role on. What is restored is a **read of who is available**, granting nothing over any submission, and it has to exist because an approver who cannot see the pool cannot pick anyone out of it. Do not read it as the venue-wide rule coming back.

**A priority-0 assignment is a standing seat, not a piece of work,** and that distinction needs its own rule. `create_submission` and `bulk_import_submissions` seat a venue's editor on every submission it receives when `_choose_editor` names one (below), and the row stays approved and uncompleted until `mark_submission_done` pays it — so "holds an open assignment" is true of an editor for every paper the venue has ever handled. The profile's task list read exactly that and told the editor their whole venue was a personal to-do list. **`scholar_tasks()`** ([20260920000000](supabase/migrations/20260920000000_editor_tasks_when_actionable.sql)) asks the narrower question instead: a priority-0 row earns a place only when the submission is waiting on the editor — nobody seated in a non-editor role yet, or every seated one settled.

**Choosing an editor is one function.** `public._choose_editor(venue, authors, submission)` ([20261206000000](supabase/migrations/20261206000000_default_editor.sql)) returns the venue's `default_editor` when that person is an accepted, active priority-0 volunteer who is neither an author nor conflicted, otherwise the only such volunteer, otherwise nobody. `create_submission`, `bulk_import_submissions` and the conflict handoff all call it. The rule used to be copied into each seating path, which is how one copy came to count an author-editor before excluding them and seat nobody. `venues.default_editor` is checked when it is set (trigger `venue_default_editor_is_editor`, RR030) and never cleared afterwards, so a paused default editor is passed over rather than forgotten. [chooseEditor.ts](src/lib/data/chooseEditor.ts) mirrors the rule only to preset the submissions list's pickers.

**A conflict steps a seated editor down.** An `AFTER INSERT` trigger on `conflicts`, `_hand_off_editor_on_conflict`, calls `_hand_off_editor`, which deletes the conflicted scholar's approved, uncompleted priority-0 seat on a submission still under review, then seats whoever `_choose_editor` names. Removing the seat forfeits nothing, because no priority-0 seat is paid before done. It is a trigger so that it holds however a conflict is written, and it queues its own emails (`SubmissionHandedOff`, or `SubmissionEditorConflicted` to the other editors and admins) because the departing editor can no longer read the assignments that would say who replaced them. For the same reason those rows are unattributed (`sender` null), as `UnmatchedNameJoined`'s are. The same migration made the conflicts INSERT policy require a volunteer's conflict to be **their own**. It only checked that the named scholar volunteered at the venue, so any volunteer could record a conflict for another, and once conflicts unseat editors that would let any reviewer remove one. `accept_authorship` calls the same function when a paper's editor turns out to be one of its authors.

It is `SECURITY DEFINER`, and here that is load-bearing rather than habitual, for the same reason as `submission_has_editor`. Answering the question means aggregating over the submission's **sibling** assignment rows, and the `assignments` SELECT policy admits those to an editor only `and not public.isConflicted(submission)`. Run as the caller, a conflicted editor would see no siblings, every one of their submissions would report "nobody is seated", and the rows would go straight back onto the list — the failure points in the direction that adds rows rather than hides them. [scholar_tasks.sql](supabase/tests/rpc/scholar_tasks.sql) pins that case, and it fails if the function is ever "simplified" to `SECURITY INVOKER`.

A third near-copy, in `SupabaseCRUD.requestCompensation`, picked email recipients by a rule that omitted the priority-0 editor branch and treated admins as a fallback rather than a first-class branch, so the two people most able to act on a compensation request were often the two who never heard about it. It then used the same three-branch union, but computed it in the browser from assignments the requester's RLS hides, so in practice it still found only the admins. The union is now computed in SQL by `request_compensation`, which returns it as `recipients`, minus the requester and anyone conflicted.

### Offers, not bids

What a volunteer places on a submission is an **offer** (to review), and placing one is **volunteering**; the platform once called these bids, and [20261213000000](supabase/migrations/20261213000000_offers_not_bids.sql) renamed them throughout. It renames in place so no row is lost — `assignments.bid` → `offer`, `roles.biddable` → `takes_offers`, `roles.max_bids` → `max_offers`, `submissions.bidding_closed` → `offers_closed`, `bidding_digests` → `volunteer_digests`, and the functions with `ALTER FUNCTION … RENAME` so the policies and triggers that call them keep their references — then recreates each function whose body named the old terms. Stored event names (`NewBid` → `NewOffer`, `BidDeclined` → `OfferDeclined`, `CallForBids` → `CallForVolunteers`, `BiddingDigest` → `VolunteerDigest`) move in `emails` and `notification_settings`, after the new keys are seeded and before the old ones are deleted, since `notification_settings.event` cascades from `notification_preferences`. Older migrations, and their filenames cited below, keep the old words.

### Declining an offer, and who writes which assignment column

[20261004000000](supabase/migrations/20261004000000_decline_bids.sql) gives an offer a third state (#195).

**States.** An offer is one of:

- **pending**: `offer and not approved and declined_at is null`.
- **approved**.
- **declined**: `declined_at`, `declined_by` and `decline_reason` are all set.

**Constraints.** Three check constraints keep these states coherent:

- A decline always has a reason, 1–1000 characters after trimming.
- Only an unapproved, uncompleted offer can be declined.
- `declined_by` is `on delete set null`, so the decline outlives an erased approver.

**Columns, not a separate table.** The decline lives in columns on the row so that every existing "pending offer" filter can see it with no join:

- the submission page,
- the submissions list's offer count,
- `assignmentsForApprovalQuery` (the approver's profile list).

The cost is that the SELECT policy's open-review branch had to be narrowed to `approved` rows. Otherwise authors would have read the reasons their reviewers' fellow volunteers were turned down.

**Two embeds needed fixing.** `declined_by` is a second foreign key from `assignments` to `scholars`, so PostgREST no longer resolves `scholars(*)` on its own. The two embeds that used it now name `scholars!assignments_scholar_fkey`.

**`decline_offer(_assignment, _reason, _reason_id)`** is SECURITY DEFINER and the only intended writer of the decline columns. How it works:

- It authorizes with `can_approve_assignment` and also refuses a conflicted approver.
- It returns `RR017` when the offer is no longer pending, so two approvers answering at once cannot both win. The client maps that to `OfferNotPending`.
- `SupabaseCRUD.declineOffer` then sends the `OfferDeclined` template to the volunteer. That template is consequential (not `optional`), names the approver with a mailto as `AssignmentApproved` does, and carries the reason as an escaped argument.

**Withdrawing and reversing.**

- The DELETE policy now requires `declined_at is null`. A volunteer cannot remove a declined offer, and so cannot volunteer again.
- An approver reverses a decline by approving the offer. No separate action exists for it.

**`enforce_assignment_updates`** is a BEFORE UPDATE trigger. It closes a gap older than declining. The UPDATE policy admits the assignee's own row, and RLS cannot be column-specific, so an assignee could approve their own offer or complete their own assignment. The trigger enforces per column:

- `scholar`, `role`, `submission`, `venue` and `offer` are immutable (`RR018`).
- `approved`, `completed` and the decline columns require `can_approve_assignment` (`RR018`).
- The assignee keeps `preferenceid` and `compensation_requested_at`.
- Flipping `approved` to true clears the decline columns. That is how the reversal above works without the decline-only-offers check refusing it.

The trigger is SECURITY INVOKER and only enforces when `current_user = 'authenticated'`:

- **Which writes it guards:** direct client writes, the one path with no other check.
- **Which writes it leaves alone:** the definer RPCs that legitimately write the row (`complete_assignment`, `mark_submission_done`, `decline_offer`). They run as `postgres` and authorize the caller themselves.
- **Tests:** [supabase/tests/rls/offer_decline_rls.sql](supabase/tests/rls/offer_decline_rls.sql) and the UPDATE section of `assignments_rls.sql` cover both rules.

### Decline reasons

[20261020000000](supabase/migrations/20261020000000_decline_reasons.sql) lets each venue define the wording approvers decline with (#218).

- **`decline_reasons`** mirrors `preference_levels`: ordered by `rank` (unique per venue, swapped through a sentinel to reorder), text unique per venue and 1–1000 characters, readable by any signed-in scholar, writable by venue admins, audited and on realtime.
- **Defaults** come from an AFTER INSERT trigger on `venues` (`_seed_decline_reasons`, owner-only), so every path that creates a venue gets them, the proposal RPC and test fixtures included. The migration backfilled existing venues.
- **One or the other.** `decline_offer` takes the approver's text in `_reason` or a venue reason in `_reason_id`, and refuses both, and a reason from another venue. The client sends one by passing either a string or a `DeclineReasonRow` to `declineOffer`.
- **The text is copied.** A chosen reason's text is written into `decline_reason`, so editing or deleting the reason never rewrites what a volunteer was told, and every reader of `decline_reason` (the pages, the email) works unchanged. `decline_reason_id` (`on delete set null`) records which reason it was, for counting declines; it is approver-only under `enforce_assignment_updates`, and approving clears it with the rest.
- **The email** sends the stored reason, returned by the RPC, as `OfferDeclined`'s `$5`, in quotes so it reads as the approver's words.

### Closing volunteering for a submission

`submissions.offers_closed` (default false) is set from the **Open to volunteers** checkbox through the RPC `set_submission_open_to_volunteers(_submission, _open)`. Three rules read it, and all three are in the database, because the UI only hides buttons:

- **New offers.** `place_offer` refuses them with `RR026` through `submission_offers_closed(submission)`, a one-bit `SECURITY DEFINER` predicate in the `submission_has_editor` shape, granted to `authenticated` only. It was written for the offer branch of the `assignments` INSERT policy, which could not read `submissions` inline (the `submissions` SELECT policy reads `assignments`, so the planner reports infinite recursion); that branch is gone now that offers go through `place_offer` (see § What a volunteer says they can evaluate).
- **Sight.** The volunteer branch of the `submissions` SELECT policy (an accepted volunteer on a role that takes offers) now also requires the submission to be open to volunteers, or the caller to hold any assignment on it. That reads the policy's own row, so it needs no helper. [canViewSubmission.ts](src/lib/data/canViewSubmission.ts) mirrors it.
- **Who may change it.** Anyone who may answer volunteers for the submission: `set_submission_open_to_volunteers` requires `can_approve_assignment` for some role that takes offers at the venue, so a venue admin, the submission's editor, or the holder of an offer-approving role seated on it, such as its Associate Editor. It is an RPC rather than a column grant because the `submissions` UPDATE policy admits only authors and editors, and widening it to approvers would also hand them the title, type and expertise. So `offers_closed` is left out of the client column grant, like `status`, and the RPC is the only client path that writes it. The submission page shows the checkbox on the same test, through [canApproveAssignment.ts](src/lib/data/canApproveAssignment.ts).

The Monday digest's `open_seats` also leaves closed submissions out (see Notifications). Existing offers are untouched: closing blocks only new ones. The submissions page keeps a pending offer's Withdraw button after volunteering closes, because the offer still counts against its volunteer's budget (below).

### What a volunteer says they can evaluate

[20261214000000](supabase/migrations/20261214000000_expertise_prompts.sql) makes every offer carry the volunteer's answer to the venue's question about the paper, and makes joining a role carry both answers.

- **`offer_expertise`**, one row per offer (`assignment` primary key, cascading on delete). It is a table of its own rather than a column on `assignments` because authors in open review can read approved assignment rows, and the answer is for the approvers. Its SELECT policy admits the volunteer and anyone who `can_approve_assignment`; nobody may write it directly.
- **`place_offer(_submission, _role, _expertise, _preference)`** is the only way to place an offer. It refuses a blank answer (`RR031`), an offer from someone who is not an accepted, active volunteer in the role, and a submission closed to volunteers (`RR026`), then inserts the assignment and its answer in one transaction. `enforce_offer_rules` still fires on that insert. The self-offer branch of the `assignments` INSERT policy is gone, so the question cannot be skipped by inserting directly.
- **Joining.** `create_volunteer` and `accept_role_invite` take `_expertise` and `_papers`, required (`RR031`) only when the caller seats themselves; staff seating someone else cannot answer for them. The questions are `venues.role_expertise_prompt` and `venues.offer_expertise_prompt`, null for the defaults in the locale ([expertisePrompts.ts](src/lib/data/expertisePrompts.ts)).
- **Profiles.** `scholars.topics` and `scholars.methods` are free text, edited like `status` and restarting its reminder clock; erasure empties them and deletes the scholar's offer answers.
- **Tests:** [supabase/tests/rpc/place_offer.sql](supabase/tests/rpc/place_offer.sql).

### Offer budgets and the rules on placing an offer

[20261011010000](supabase/migrations/20261011010000_bid_budgets.sql) caps how many submissions a volunteer may volunteer for per role, and moves the other offer rules the UI enforced into the database. [20261018000000](supabase/migrations/20261018000000_max_bids.sql) replaced its proportional cap (a percent of submissions under review, a floor, and three times the volunteer's `papers`) with one fixed number, `roles.max_offers`; roles whose cap was off kept none, and the rest got the default of 5.

- **The budget.** `_offer_limit(_role, _scholar)` returns `used` (offers in the role on submissions with `status = 'reviewing'`, in any state) and `offer_limit`, the role's `max_offers` (null for no limit; a check constraint keeps it at least 1). `volunteers.papers` no longer enters it: it remains a soft cap shown to approvers, not a limit on volunteering. It answers for any scholar, so it is owner-only (the underscore puts it under `definer_grants.sql` check 3); clients call `my_offer_budget(_role)`, which passes `auth.uid()`.
- **The trigger.** `enforce_offer_rules`, BEFORE INSERT on `assignments`, checks an offer a scholar places for themselves, unless they may approve it (`can_approve_assignment`). It raises `RR026` for a role that takes no offers, a submission not under review, a second row for the same submission, role and scholar, or a role whose approved count has reached `desired_assignments`; and `RR025` when `used >= offer_limit`. `createAssignment` maps these to `OfferNotAllowed` and `OfferLimitReached`.
- **Why a trigger.** An RLS clause would refuse with a bare `42501`, and the client could not say which rule applied. A unique index would have to pass over duplicate offers already in the hosted data; the trigger only judges new rows, so old offers stay. Note it runs before the INSERT policy, so an offer failing both reports the trigger's code.
- **Races.** It takes `pg_advisory_xact_lock` on the scholar and role before counting, so two offers placed at once cannot both take the last slot.
- **Tests:** [supabase/tests/rls/offer_budget_rls.sql](supabase/tests/rls/offer_budget_rls.sql).

### One rule: an inactive venue takes no new work

[20261108010000](supabase/migrations/20261108010000_inactive_venue_rules.sql) makes `venues.inactive` a rule in the database rather than only a page the interface draws (#42). `isVenueInactive(_venueid)` is the one definition; it is `security invoker`, since venues are world-readable, so it stays out of the definer grant sweep. Each refusal raises **RR028**.

- **Where it is enforced.** A BEFORE trigger on `submissions` refuses any insert, and an update that reopens volunteering (`offers_closed` true → false), because two paths insert submissions: `create_submission` and `bulk_import_submissions`. (Clients have no INSERT on the table.) A refused `create_submission` rolls back the charges it wrote first. A BEFORE trigger on `volunteers` refuses an insert, or a stopped volunteer turning themselves back on, unless the caller is role staff (`can_staff_role`) or a steward. These are triggers rather than policy clauses because `create_volunteer` and `accept_role_invite` are SECURITY DEFINER and write past RLS. `enforce_offer_rules` refuses a non-approver's offer, and `queue_call_for_volunteers` refuses after its authorization check.
- **What stays open.** Configuration, staffing (invitations, staff adding someone, an invitee accepting), approvers' own assignments, and everything that settles work in flight: approving charges, completing assignments, closing submissions and volunteering, thanks. Stewards count as staff because `approve_venue_proposal` seats the proposal's editors in a venue that starts inactive.
- **Who gets in.** The venue layout's closed page is for everyone but the venue's admins and its participants: anyone with an approved, uncompleted assignment on a submission still under review, or who wrote one. The layout load asks `isVenueParticipant` only when the answer decides something (an inactive venue, a signed-in non-admin), and once that work is done the next reload shows the closed page.
- **Reporting.** `SupabaseCRUD.error` maps RR028 and RR016 to their own messages whatever the call site expected, through `RULE_ERRORS`, so a write added later that hits either rule reports it by name. The `remind` job still sends SubmissionsReady for an inactive venue, since it goes to a submission's own editors, who can get in; SubmissionsNeedEditors goes to the admins alone, since an editor with nothing assigned could not get in to claim one.

### Hosted reviewing

A venue can have its papers reviewed here rather than in another system ([#59](https://github.com/reciprocalreviews/reciprocalapp/issues/59)). [20261228000000](supabase/migrations/20261228000000_hosting_switch.sql) adds the switch; the forms and stages that use it come in later milestones.

- **Two switches, two people.** `venues.hosting_enabled` is a steward's, through `set_venue_hosting_enabled`; `venues.hosts_reviews` is an admin's, through `set_venue_hosts_reviews`. Neither is in the UPDATE column grant, because a policy cannot tell which column an admin is changing. `manuscript_id_pattern` and `review_waits_for_payment` are ordinary granted columns.
- **What turning it on needs.** `set_venue_hosts_reviews` refuses without a steward's permission (`RR043`), a pattern (`RR044`), or two people who could cover for each other (`RR045`). `_venue_cover` counts distinct admins and active, accepted priority-0 volunteers; `venue_cover` returns them to the venue's admins and stewards only, since a role's roster can be hidden. A check constraint holds the first two whatever writes the row. Losing cover later is a warning in settings.
- **Papers remember.** `submissions.hosted` is set when a paper is submitted, so switching a venue leaves papers under way alone. `stage` is set for hosted papers only; `status` keeps its meaning, whether payments are settled, for every paper.
- **`submitter` is unreadable.** It names an author, so it is left out of the SELECT grant and of `SubmissionRow`, like `authors` (#254).
- **Entry.** `create_submission` refuses at a hosting venue (`RR046`, in `RULE_ERRORS`), since it records a paper submitted elsewhere. `bulk_import_submissions` does not.
- **Drafts are their own table.** `submission_drafts` ([20261229000000](supabase/migrations/20261229000000_submission_drafts.sql)) is separate from `submissions` so that no query over submissions can return one. Its policies admit only `creator`, `service_role` has no grant, and it is neither audited nor in the realtime publication. Clients can select and delete, but write only through `create_submission_draft` (`RR047` where papers are reviewed elsewhere, `RR048` past twenty drafts per person and venue) and `save_submission_draft`.
- **Two tabs.** Each save names the `revision` it was made from, and `save_submission_draft` refuses an old one (`RR050`). [autosave.ts](src/lib/data/autosave.ts) sends one save at a time, a second after typing stops, so a tab can't look stale to itself. A failed save keeps the change for a retry; a stale one ends saving in that tab.
- **Questions.** `submission_questions` holds a venue's questions, readable by anyone signed in and written by its admins, and is audited like other settings. A draft keeps its answers as `jsonb` keyed by question id, so editing a question's wording keeps its answers.
- **File kinds.** `venue_file_kinds` holds the files a venue takes from authors, with the same access and auditing as its questions, and the same `submission_question_audience` for who can open them. Formats are a closed enum, `file_format`, so that nothing a browser would run and no macro-enabled document can be allowed by a setting. `set_venue_hosts_reviews` adds a manuscript when the venue has no kinds, and a unique index on the name keeps two kinds from downloading under one name. Uploading is not built yet.
- **Submitting.** `submit_draft` ([20261230000000](supabase/migrations/20261230000000_submit_and_pay.sql)) checks everything a draft leaves unchecked (`RR051`), numbers the paper, charges its authors, seats its editor and deletes the draft, in one transaction. It takes the revision the author was looking at, so what they submit is what they saw. `_charge_authors` and `_seat_editor` are shared with `create_submission`. `draftProblems` in [submissionDraft.ts](src/lib/data/submissionDraft.ts) says the same things first; the function decides.
- **Two author lists.** `submissions.authors` still holds only accounts, because recusal, visibility and charges work on accounts. `submission_people` is the full ordered list. Clients have no grant on it and read it through `submission_people_for`, which follows `can_see_submission_authors` and returns addresses only to authors and to editors who aren't recused.
- **Answers are copies.** `submission_answers` keeps each question's wording, kind and audience as they were. Its policy calls `can_read_answer`.
- **Manuscript IDs.** `_next_manuscript_id` takes the next number under a row lock on `venue_manuscript_numbers` and skips IDs already in use. The counter has its own table with no grants, because everyone can read `venues` and it would show how many papers a venue gets. `enforce_submission_author_edits` refuses changes to a hosted paper's ID or authors (`RR053`), except from `accept_authorship`, which sets a transaction-local flag that no client can.
- **Waiting for payment.** `review_waits_for_payment` is a trigger on opening a submission to volunteers and on approving an assignment (`RR052`), since a dozen functions seat people. It lets priority 0 through. `awaits_payment` answers false for anyone who may not see the authors. Bulk actions report these papers as `unpaid` rather than failing.
- **Invitations.** `author_invitations` ([20261231000000](supabase/migrations/20261231000000_link_coauthors.sql)) follows `email_verifications`: the link's secret exists only in the email, and the table keeps its sha256 hash, so reading the table can't answer for anyone. It has one row per message, so every link in date works and erasure can find each message. No role has a grant on it. `submit_draft` calls `_invite_author` for each person without an account, which sends nothing where `site_url` is unset; `invite_author` sends another (`RR054` within a minute, `RR055` when there is nobody to invite).
- **Withdrawal.** `withdraw_submission` ([20270101000000](supabase/migrations/20270101000000_withdraw_and_author_changes.sql)) sets `stage` to `withdrawn` and returns only what became of the tokens (`returned`, `waiting`, `kept` or `none`). It locks the paper, its assignments and its charges first, so an approval or payment in progress either counts or is refused. Work was done if anyone above priority 0 has an approved assignment, or any assignment is completed. Refunds go through `_refund_authors`, shared with `refund_submissions`; when the reserve is short (`RR003`) it runs again leaving them proposed. `review_waits_for_payment` refuses new assignments and opening to volunteers (`RR056`), and `propose_thanks` refuses thanks.
- **Author changes.** `author_change_requests` has at most one `proposed` row per paper (a partial unique index, `RR059`) and no client grant; authors and unrecused editors read it through `author_changes_for`, which hides who decided. `_checked_authors` applies the rules both when a list is proposed and when it is approved, since someone may link an account in between, and refuses to drop anyone charged (`RR057`). `_apply_authors` then updates `submission_people` and `submissions.authors` together. `settle_disowned` removes or keeps someone who says they didn't write the paper, logging a removal as an approved change. A paper that is withdrawn or done refuses all of these (`RR058`).
- **Answering.** `authorship_invitation` and `decline_authorship` are callable signed out and take the secret; `accept_authorship` needs a session. All three read the link's state from `_invited_person`, and the two that write read it again under a row lock. `disclaim_authorship` is for someone listed by account. `_tell_handlers` emails the seated editor, or everyone who could be, with a null sender, because a sender can read who a message went to.
- **Tests:** [venue_hosting.sql](supabase/tests/rpc/venue_hosting.sql), [submission_drafts_rls.sql](supabase/tests/rls/submission_drafts_rls.sql), [submit_draft_rls.sql](supabase/tests/rls/submit_draft_rls.sql), [author_invitations_rls.sql](supabase/tests/rls/author_invitations_rls.sql), [withdraw_submission_rls.sql](supabase/tests/rls/withdraw_submission_rls.sql), [author_changes_rls.sql](supabase/tests/rls/author_changes_rls.sql), [venueHosting.end.ts](end2end/venueHosting.end.ts), [submissionDrafts.end.ts](end2end/submissionDrafts.end.ts), [submitDraft.end.ts](end2end/submitDraft.end.ts), [authorship.end.ts](end2end/authorship.end.ts) and [withdrawal.end.ts](end2end/withdrawal.end.ts).

### Assignment loads

[20261019000000](supabase/migrations/20261019000000_assignment_loads.sql) adds `assignment_loads(_venue, _scholars)`, the counts behind every `used / cap` indicator ([LoadIndicator.svelte](src/lib/components/LoadIndicator.svelte), indexed by [load.ts](src/lib/data/load.ts)).

- **Why `SECURITY DEFINER`.** The counts were read from `assignments` on the client, under its SELECT policy, which shows an associate editor only the submissions they can approve on. A reviewer busy elsewhere in the venue read as free. The function counts past the policy and returns only `(scholar, role, count)` rows: approved, uncompleted assignments per role in `_venue`, and one `role = null` row per scholar for every other venue, without priority-0 seats, which a sole editor holds on every submission for its life.
- **Who gets rows.** A venue admin, or a scholar who is an accepted volunteer in, or holds an active seat in, the priority-0 role or a role that approves another. The volunteer half mirrors [isVenueApprover.ts](src/lib/data/isVenueApprover.ts), so the volunteers page, which shows the column on that test, gets numbers for an editor with no papers yet. Anyone else gets no rows. EXECUTE is revoked from `anon` in the same migration. Since [20261104000000](supabase/migrations/20261104000000_reviewer_fit.sql) this test is `can_scout_volunteers(_venue)`, shared with `completed_counts`.
- **Paging.** It orders its rows so `getAssignmentLoads` can page past `max_rows` with `allRows`; a roster passes every volunteer.
- **A volunteer's own count** needs no RPC: `getScholarActiveAssignmentRoles` reads their own rows, which the SELECT policy always admits.
- **Tests:** [supabase/tests/rls/assignment_loads_rls.sql](supabase/tests/rls/assignment_loads_rls.sql).

### Reviewer fit

[20261104000000](supabase/migrations/20261104000000_reviewer_fit.sql) lets the volunteers roster rank volunteers by evidence of fit, for those who assign. Volunteering is a permanent record, so a venue whose open call drew many people without the expertise cannot remove them. It can rank them instead.

- **Three signals, none a judgment.** `venueRoles` finds accepted records, current or former, in the venue's invite-only roles and its top role, and the page adds `venue.admins`. Open roles don't count, or volunteering twice would earn a track record. It is computed on the client, because those two kinds of roster are listed to every viewer whatever `volunteer_visibility` says, so the page always has all of them. `completed_counts(_venue, _scholars)` counts each volunteer's approved, completed assignments at the venue, in any role. `venues.relevant_venues` lists other venues whose authors are likely reviewers, and a volunteer matches when a title in their `orcid_profiles.work_journals` names one. Nothing records an opinion about anyone.
- **Who sees it.** `completed_counts` is `SECURITY DEFINER` behind `can_scout_volunteers`, the gate `assignment_loads` uses, with EXECUTE revoked from `anon`. The page ranks, badges and offers the Suggested view only when `canContact` holds. Everyone else gets the plain order, since an order ranked on evidence they cannot see would disclose it, which is the rule offer ordering by balance already follows.
- **Matching** lives in [trackRecord.ts](src/lib/data/trackRecord.ts), and the roster and the settings preview both call it, so the preview shows what the roster will do. Each `relevant_venues` element is one venue, with its names separated by commas. Titles and names are reduced to identifying words: case, accents, punctuation, numbers, ordinals and filler such as _proceedings_, _of_ and _ACM_ are dropped. A name matches when its words occur together and in order, where a word of three or more letters may abbreviate another (`comput` for `computing`). A one-word name must match a whole word, so an acronym never matches inside another word.
- **Order.** [volunteersView.ts](src/lib/data/volunteersView.ts) sorts by standing, then tier (a vetted role or reviewed here, published in a relevant venue, neither), then family name. Suggested drops the third tier and `hiddenBySuggestion` counts what it dropped, so the page can say so.
- **Tests:** [completed_counts_rls.sql](supabase/tests/rls/completed_counts_rls.sql), [trackRecord.unit.ts](src/lib/data/trackRecord.unit.ts), [reviewerFit.end.ts](end2end/reviewerFit.end.ts).

### Claims and unmatched assignments

[20261004010000](supabase/migrations/20261004010000_unmatched_assignments_and_claims.sql) lets a venue import a backlog before everyone named in it has an account.

**Unmatched assignments.** [`public.unmatched_assignments`](supabase/schemas/unmatched_assignments.sql) holds `(venue, submission, role, name)`, unique per `(submission, role)`.

- **Who writes it:** `bulk_import_submissions` and `assign_submissions`, for any entry that carries `name` instead of `person`. The entry still counts toward the row's one-per-role and one-priority-0 checks, so an unmatched editor stops the sole-editor fallback. The row is still counted as `waiting`, though; `_row_editor_seated` tracks that separately from `_row_priority_zero`.
- **Who reads it:** SELECT and DELETE are `(can_approve_assignment(submission, role) or isPriorityZero(venue)) and not is_recused(submission)`: the assignments SELECT predicate, widened so top-role holders see every row, because an imported backlog usually has no editor seated and a non-admin editor-in-chief otherwise saw none of it. There is no INSERT or UPDATE grant for `authenticated`. The submissions page shows a count (`head: true`) and links to `/venue/[id]/submissions/unmatched`, which lists the viewer's rows grouped by name and role.
- **Choosing who to match:** [`VolunteerPicker`](src/lib/components/VolunteerPicker.svelte), also used in the bulk import table's person cells, works only on the role's accepted, active volunteers (`volunteersFor`), built from the commitments the page already loads. [`suggestCandidates`](src/lib/data/matchPersonName.ts) offers near misses (names within 2 single-letter edits, in any word order, with agreeing initials free; at most three, and none when nobody is that close) and `searchCandidates`, opened on request so hundreds of rows are not hundreds of search boxes, filters by name-word prefix, email or ORCID iD, both in the browser with no new queries. They only order and filter; `matchPersonName` stays exact, and the RPC still enforces `RR019`. Tied and chosen volunteers render through [`ScholarPreview`](src/lib/components/ScholarPreview.svelte), the one component for a scholar's name, email, ORCID iD and mirrored affiliation, which the submission page's offer, assignee and declined rows and the volunteers list use too. Callers pass it data, never markup, so no page grows its own variant; for email and iD, `undefined` means the viewer may not see it and `null` means there is none.
- **`match_assignments(_venue, _name, _role, _scholar)`:** loops only over the rows under an exact name and role that the caller passes the same predicate for, and raises when there are none. It requires an accepted, active volunteer (`RR019`), and skips authors, conflicted scholars and filled roles. It approves the scholar's existing row there (typically a claim) rather than inserting a second one. The client sends the same `SubmissionsAssignedEditor` digest the import sends.
- **`add_to_role_and_match(_venue, _name, _role, _scholar)`:** gated on `can_staff_role`, for a caller who has confirmed the scholar agreed. It seats them through `create_volunteer` (accepted, with the welcome grant), turns an unanswered invitation into an acceptance, resumes a paused record, and refuses a declined one (`RR027`), then returns `match_assignments` in the same transaction.
- **`add_to_role(_role, _scholars)`:** the invite form's **They already agreed** path, gated on `can_staff_role`, one transaction for the list. No record → `create_volunteer` (accepted); an unanswered invitation → accepted on their behalf; declined → `RR027`; already accepted, paused included → `RR004`. It and `add_to_role_and_match` seat an existing record through the owner-only `_enroll_volunteer`, which pays the first-role welcome grant and queues `RoleEnrolled`.
- **`assign_submissions(_venue, _role, _rows, _dry_run)`:** seats people in one role on submissions the venue already has, from `{externalid, person}` or `{externalid, name}` rows the [bulk assign page](src/routes/[[lang]]/venue/[venueid]/submissions/assign/+page.svelte) resolves with [assignmentList.ts](src/lib/data/assignmentList.ts), which takes the ID from whichever cell holds a number and, unlike the importer's matcher, resolves a lone first or last name that only one of the role's volunteers has (passing that match to `VolunteerPicker` so a shared one offers the right choices). It admits `isAdmin` or `isPriorityZero`, as `bulk_import_submissions` does. The submissions list calls it too, with `{externalid, person}` rows in the editor role, to assign editors to many submissions at once; that is the only route by which an editor who is not an admin can seat someone other than themselves, since the assignments INSERT policy lets them seat only themselves. Every row gets a verdict, and with `_dry_run` nothing is written and the verdicts are the page's preview; the checks live in the database because authorship and conflicts on another scholar's behalf aren't fully readable to the caller. A real run seats `ready` rows (approving an existing claim, as `match_assignments` does), keeps `keep` rows as unmatched assignments, and skips the rest rather than raising, so a list that went stale between check and confirm costs only those rows. The client sends one `SubmissionsAssigned` digest per scholar in `seated_by` and collapses the notices into one `emailedCount` banner.
- **Name matching:** `person_name_key(text)` is the immutable SQL twin of `nameTokens` in [matchPersonName.ts](src/lib/data/matchPersonName.ts): NFD with combining marks stripped, lowercased, split on non-alphanumerics, words sorted. `scholars_name_key_index` indexes it. `unmatched_name_scholars(_venue, _name, _role)` returns up to 20 scholars with the same key, with email and ORCID iD, to a caller who passes `can_staff_role`; the unmatched page offers them beside the role's volunteers.
- **`UnmatchedNameJoined`:** an `AFTER INSERT OR UPDATE OF name` trigger on `scholars` calls owner-only `_notify_unmatched_name_joined` whenever the key changes, inside an exception block so saving a name never fails on it. Recipients are the three branches of `can_approve_assignment` for each matching row plus the venue's accepted, active top-role holders, minus anyone recused and the scholar; one row per recipient per venue, unattributed (`sender` null) so the scholar cannot read who the approvers are.
- **Audited.** The table is in the `audit_log` trigger list.

**Claims.** A claim is an assignment with `not volunteer and not approved and compensation_requested_at is not null`. There is no new table, so every approver query that already reads assignments sees claims.

- **`request_compensation(_venue, _externalid, _role)`** replaces the client's old lookup. That lookup was not scoped to the venue, and RLS hid the submission from anyone without a seat on it. Its fallback, `createAssignment(offer=false, approved=false)`, also failed the INSERT policy for anyone who could not approve. The RPC stamps an existing row, or inserts a claim, and returns `{submission, recipients, title, role, requester, tier, approver_role}`; `title`, `role` and `requester` are for the email, which the requester may not otherwise be able to read. `tier` picks the template (`CompensationRequested`, `CompensationRequestedToEditors`, `CompensationRequestedToAdmins`), so the email says why it reached them ([20261013000000](supabase/migrations/20261013000000_compensation_request_tier.sql)). `recipients` is tiered rather than every approver: the holder of the role's approving role on the submission; if none, its priority-0 editors; if none, the venue's admins, each tier minus the requester and anyone conflicted before testing it for emptiness ([20261008000000](supabase/migrations/20261008000000_compensation_request_recipients.sql)). Unlike `offer_notice_recipients` it falls back, because a request is pay owed and must reach someone. Error codes:
  - `RR020`: unknown manuscript ID.
  - `RR021`: already paid.
  - `RR022`: declined.
  - `RR023`: a claim in a priority-0 role.
  - `RR024`: not a volunteer in the role, or an author.
- **`complete_assignment`** accepts an unapproved row only if it is a claim, declined or not, and sets `approved` and `completed` together. Setting `approved` clears any decline through `enforce_assignment_updates`, so paying a declined claim is how an approver reverses the decline.
- **`decline_offer`** and `assignments_decline_only_offers_check` accept a claim as well as an offer. `declineOffer` sends `ClaimDeclined` instead of `OfferDeclined` for one. That email links to the venue, because a claimant may not be able to see the submission.
- **Approver queues** (`assignmentsAwaitingCompensationQuery` and the `remind` function's compensation family) drop `approved` and add `declined_at is null`. `mark_submission_done` still blocks only on approved rows, so a pending claim does not hold a submission open, and it can still be paid afterwards.
- **Tests:** [supabase/tests/rls/unmatched_assignments_rls.sql](supabase/tests/rls/unmatched_assignments_rls.sql); staffing, the name notice and add-and-match in [supabase/tests/rpc/unmatched_name_joined.sql](supabase/tests/rpc/unmatched_name_joined.sql); the recipient tiers in [supabase/tests/rpc/request_compensation_recipients.sql](supabase/tests/rpc/request_compensation_recipients.sql).
- **Mapped errors stay short.** `rpcError` (beside `rpcErrorKey`) leaves the raw PostgREST error off the banner when its code maps to a localized message; only unmapped failures show the monospace detail line.

### Resubmission links and per-type cost

A submission records its predecessor two ways: `submissions.previous` is an internal foreign key (`on delete set null`) to another submission, preferred wherever the chain is displayed; `submissions.previousid` is the legacy free-text external manuscript ID, retained for predecessors not on the platform (and matched against `externalid` within the same venue only as a fallback). Individual submissions set `previous` from a dropdown of the author's own prior submissions in the venue — choosing one mirrors its external ID into the (then read-only) `previousid` field **and auto-selects the matching revision submission type** (the `submission_types` row whose `revision_of` points at the predecessor's type). A typed external ID that matches one of the author's priors does the same best-effort. `bulk_import_submissions` best-effort resolves each row's `previousid` to an on-platform `previous` (exact `externalid` match within the venue).

Submission cost is **per submission type**: `submission_types.submission_cost` (`not null default 0`); there is no venue-wide submission cost. Each type is a different amount of work, so a resubmission — being its own revision type — simply carries its own cost; no separate resubmission cost exists. Admins edit a type's cost in the submission types table on the venue dashboard, or in the setup page's token planner ([TokenPlanner.svelte](src/routes/[[lang]]/venue/[venueid]/settings/TokenPlanner.svelte), arithmetic in [tokenPlan.ts](src/lib/data/tokenPlan.ts)), which sets each type's cost against Σ `compensation.amount` × `roles.desired_assignments`. The comparison is advisory and lives only in the client: amounts are edited one at a time, so a database check would refuse every intermediate state of an adjustment. `approve_venue_proposal` gives a paying venue's default type a cost of 20 ([#57](https://github.com/reciprocalreviews/reciprocalapp/issues/57)). The new-submission form charges the selected type's cost, and the bulk-import RPC sizes the mint by summing each **written** row's submission type cost — a row skipped because the venue already has that external ID funds nothing.

`create_submission` enforces that the author charges add up to that cost (`RR007`) and that no author is listed twice (`RR008`) ([20260816000000](supabase/migrations/20260816000000_submission_cost_and_authors.sql)). Both rules previously lived only in the new-submission form, so they held for callers who came through the form and for no one else — anything reaching the RPC directly could name its own price, and a duplicated author was charged twice for one manuscript because the RPC's loop indexes the authors array positionally. Neither can be a `CHECK` constraint: the cost rule spans two tables, and the duplicate rule must not apply to bulk-imported submissions, which arrive by a different path with no payments. The same call also verifies that the submission type belongs to the venue being submitted to, which was never checked. `src/lib/data/charges.ts` is the client half, so the form can refuse before the round trip rather than instead of it.

`RR009` completes the set ([20260817010000](supabase/migrations/20260817010000_create_submission_author_check.sql)): the caller must be one of `_authors`, or an admin of the venue (which is how DESIGN's "submissions can be added manually by editors" works). The RPC previously required only that _someone_ was signed in, and self-service ORCID sign-up makes that a low bar — so any account could create a submission at any venue and leave proposed charges sitting against scholars who had never heard of it, each of which the charged scholar then sees on their dashboard and now receives mail about. The form's `isNonAuthor` guard remains, but it was never a control: it only evaluates once an ORCID lookup has resolved, and nothing obliges a caller to use the form. It now exempts venue admins too, so it admits exactly what the RPC does ([#153](https://github.com/reciprocalreviews/reciprocalapp/issues/153)); before that the form was stricter than the database on the one path the manual add exists for, and an editor filling it in for someone else got no balance check and no submit button. For the same reason the form no longer pre-fills an admin as the first author — the prefill's premise is that a non-author's submission is refused anyway, which is what stops being true for them, and an unnoticed prefill would record the editor as a co-author of a paper they did not write.

## Locales

Localization is type-driven so the schema cannot drift from the strings:

1. [src/lib/locales/Locale.ts](src/lib/locales/Locale.ts) defines a single `LocaleText` interface — the source of truth for every user-visible string.
2. `npm run locale-schema` runs `ts-json-schema-generator` to emit [src/lib/locales/LocaleText.json](src/lib/locales/LocaleText.json).
3. `npm run locale-validate` runs `ajv` against the per-language JSON files.
4. `npm run locale` does both. Run after any change to `Locale.ts`.

The English locale file lives at [static/locales/en.json](static/locales/en.json). The root [+layout.ts](src/routes/+layout.ts) imports it through the `#locales` subpath import (declared in `package.json`) — a plain static import, so it is part of the bundle on both sides — and exposes it via `setLocaleContext()`. Components consume strings through [src/lib/locales/Text.svelte](src/lib/locales/Text.svelte) and locale-typed prop functions:

```svelte
<Text path={(l) => l.page.login.buttons.login} />
<TextField label={(l) => l.page.login.form.email.label} />
```

It stays in `static/` because `locale-validate` globs `static/locales/*.json`, and it is still served there for anything that wants a locale over HTTP — but nothing in the app fetches it any more. It used to: the root `+layout.server.ts` did `await fetch('/locales/en.json')` and returned the parsed object as load data. Both halves of that were expensive. A server load has no filesystem read for `static/` under adapter-vercel, so kit's `fetch` fell through to a real outbound HTTPS request from the function back to its own origin — 90KB fetched and parsed on every render of every non-prerendered page. And because it was _server_ load data, SvelteKit serialized all 90KB into every HTML response, and into every `__data.json` that `invalidateAll()` refetches after every write. Importing it in the universal load fixes both: universal-load return values are never serialized (which is already why the `db` instance can be returned), and in the browser it arrives inside a content-hashed chunk cached for a year.

Keep it a **static** import. A dynamic `import()` is not in the root layout's static graph, so SvelteKit emits no `modulepreload` for it, and hydration awaits every universal load before mounting — it would trade an HTML payload for a serial round trip. A second language becomes a branch in `+layout.ts`, still statically imported.

### Substitution, and why inputs are escaped

Every string passes through [interpolate.ts](src/lib/locales/interpolate.ts) — the one choke point — which makes two replacements in order: `$name` from the locale's own `shorthand` table, then `{name}` from the caller's `inputs`. An unrecognized key is left literally as `$name` or `{name}`, so a missing string shows up as a visible placeholder rather than a hole in a sentence.

`<Text markdown>` renders its result through `marked` and `{@html}`, and `marked` passes raw HTML through untouched. That makes an input _markup_, not text — and several inputs are authored by users: `venue.description`, `proposal.title`, `proposal.url`, `venue.review_system_url`. The last is also constrained in the database (`venues_review_system_url_check`: http(s) only, with no whitespace, parentheses, angle brackets, quotes or backslashes), because it is substituted into a markdown link destination, where escaping alone can't stop a `)` from ending the link early. Before this was addressed, a venue description of `<img src=x onerror=…>` executed for every visitor to that venue.

So **inputs are escaped by default in the markdown path**. A value that genuinely is markup the platform generated must say so by arriving as `Html` from [html.ts](src/lib/locales/html.ts):

```svelte
<Text
	markdown
	path={(l) => l.page.home.call}
	inputs={{ cost: tokenChip(locale().widget.tokens, 10) }}
/>
```

`html()` is the only way to opt out, which makes every exemption one `grep` away. Three details are load-bearing:

- **Shorthand is not escaped.** It is authored in the locale file beside the strings that use it, and `$delete` is `✖`.
- **Escaping is skipped in the plain-text path**, where Svelte escapes the interpolated result itself. Doing both would double-encode and show the reader a literal `&lt;`.
- **Both passes use function replacers**, so a `$1` or `$&` in a substituted value is inserted literally, and a `{name}` inside one is never re-scanned.
- **Markdown in an input survives, so links are checked after rendering.** Escaping neutralizes HTML but deliberately keeps an input's markdown (a venue's description has links), so `[A-12](javascript:…)` in a manuscript ID still rendered as a live link. `Text` passes `marked`'s output through `safeLinks` ([html.ts](src/lib/locales/html.ts)), which drops any `href` or `src` that is not `http(s):`, `mailto:` or on-site (`/`, `#`, `?`), reading the scheme as a browser does, ignoring control characters.

The current holder of an `html()` exemption is [tokenChip.ts](src/lib/components/tokenChip.ts), which renders the review-token chip as a string so it can sit inside a localized sentence — something `<Text>` cannot do with a component. It duplicates `Tokens.svelte`'s markup deliberately; the two share class names defined once in the global block in `app.html`, because Svelte's scoped styles never reach `{@html}` content. **Change one and change the other.**

## Global context

The root layout [src/routes/+layout.svelte](src/routes/+layout.svelte) sets up four context channels consumed throughout the app:

- `setDB()` / `getDB()` — database instance
- `setLocaleContext()` / `getLocaleContext()` — current locale strings
- `getFeedback()` / `addFeedback()` — global error/success notification stack. Unlike its neighbours this is **not** a context: `src/routes/feedback.svelte.ts` holds the stack in module-level `$state`, so there is no `setFeedback()` to pair with it.
- `setAuth()` / `getAuth()` — authenticated session and scholar

The chrome uses no context channel of its own. Under the nav, every route has one
**context bar** ([ContextBar.svelte](src/lib/components/ContextBar.svelte)): a teal band
naming the area you are in — a venue, the venue list, a scholar, a currency, or the site
itself — and linking to the rest of it. What each bar holds is decided in
[contextBar.ts](src/lib/data/contextBar.ts) and, for a venue,
[venueBarLinks.ts](src/lib/data/venueBarLinks.ts). Each area's layout draws its own
(`venues/+layout.svelte`, `scholar/[id]/+layout.svelte`, `currency/[id]/+layout.svelte`,
and the venue layout through VenueBar), and the root layout draws the site bar on every
route `areaDrawsBar` says no area claims, error pages included. The bar replaced the
breadcrumbs that used to trail the nav, since the only places they went — a scholar, a
currency, the help index — are what the bars name.

There are **two sticky bands**. The first is always `<Nav>`, measured into
`--nav-height`. The second is the context bar, which pins below the nav at
`top: var(--nav-height, 0px)` and measures itself into `--page-header-height` via
[measure.ts](src/lib/components/measure.ts). Page titles render in the text column on
every route, so [Page.svelte](src/lib/components/Page.svelte) draws no chrome at all.
Until the page anatomy change, Page drew a sticky title band outside venues and wrote the
same property; one app had two heading treatments, and the band's details row read as a
second row of navigation. The `top` fallback is deliberately `0px`: a sticky box whose
natural position is _above_ its threshold is pushed down to meet it, so a fallback larger
than the real nav height opens a visible gap on every first paint that then closes on
hydration. `scroll-padding-block-start` in `app.html` sums the two properties.

There is a **third**, at the other end: the beta notice, pinned to the bottom of the
viewport in [Footer.svelte](src/lib/components/Footer.svelte) and measured into
`--bottom-chrome`. That property is spent twice — as `padding-block-end` on the footer, so
its links are never underneath the bar, and as `scroll-padding-block-end`, so nothing
scrolled to lands under it. `body`'s `min-height` subtracts it as well, or the flex column
fills the viewport and parks the footer under the bar on any page short enough for `main`
to be absorbing slack. That is the pair #156 retired, reinstated because a `fixed` bar
occludes even though it cannot float mid-screen the way the `sticky` footer did.

Its fallback is `0px`, the **opposite** of the rule the two top bands follow, and for the
same underlying reason: those are always there, so guessing high only over-reserves, while
the notice is absent for anyone who has dismissed it and a non-zero fallback would charge
every page a strip of nothing. Guess in the direction that is wrong less often.

`--bottom-chrome` is also the one place `measure.ts` writes a real **layout height** rather
than an offset, which its comment used to promise it never did. It is still safe, but for a
different reason — the only gap it opens is below the footer, where there is nothing to
shift — and that distinction is worth keeping before feeding a measured property into
anything above the fold.

What that arrangement rests on is an invariant worth stating plainly: **exactly one
element writes `--page-header-height` per rendered route.** Two `ResizeObserver`s on one
custom property fight, and the jitter that produces is invisible to every test we have. It
is held by `areaDrawsBar`, which keeps the root layout's site bar off every route whose
area layout draws one, and by the venue layout drawing exactly one bar in each of its branches: VenueBar where
the page renders, a bar naming the closed venue and offering only its website for anyone
an inactive venue keeps out, and the venue list's bar when no venue matched. That layout renders nothing
else above its children: an inactive venue is shown to everyone it lets in by an `inactive`
chip that VenueBar draws from its `inactive` prop, linking admins to settings and its other
participants to the landing page, and by an `Alert` that the landing page (and, for admins,
settings) render in their own alerts zone. `measure`'s `destroy()`
removes the property, so moving between areas hands ownership back cleanly.

The title and the old breadcrumbs were both once mutable contexts that `Page` wrote from an `$effect`, and that is worth
remembering before reaching for the pattern again: an `$effect` does not run during SSR,
and the layout renders `<Nav>` before its children, so a title handed upward could not
appear in the server HTML at all. It arrived at hydration and pushed the page down on
every load, and collapsed and regrew on every client-side navigation.

### Theme

The colour theme is a `data-theme` attribute on `<html>`: `light`, `dark`, or absent, which
means "follow the device". [ThemeSwitch.svelte](src/lib/components/ThemeSwitch.svelte), the
emoji at the end of the nav row, cycles it through [src/lib/theme.ts](src/lib/theme.ts), which
also stores the choice under the `localStorage` key `rr-theme`. An inline script at the top of
[app.html](src/app.html) reads that key and sets the attribute before the first paint, so a
stored choice never flashes. It is deliberately not a cookie: the server never renders the
choice, so no page varies by reader and the CDN caching in `hooks.server.ts` is untouched. The
server cannot know which emoji to draw either, so the switch renders all three and global CSS
keyed on the attribute shows one.

The dark palette appears twice in `app.html`'s global block: once for `:root[data-theme='dark']`
and once inside `@media (prefers-color-scheme: dark)` for `:root:not([data-theme='light'])`. It
is not written once with `light-dark()`, because Safari only supports that from 17.5, and a
browser that drops the declaration drops every colour. Components write no colours of their
own, only the palette's variables; filled elements (buttons, banners, tags, the context bar) set
their text in `--background-color`, so in the dark theme they become dark text on brighter
fills, and none of them needed a dark-mode rule. Keep new components on the variables and they
get both themes for free.

## State conventions

- Svelte 5 runes (`$state`, `$derived`, `$effect`) are used throughout.
- Class-based stores (e.g. `SupabaseCRUD`) hold reactive state in `$state` fields. The `.svelte.ts` extension marks a module as rune-aware.
- Prefer `$derived` over `$effect` for computed values; reach for `$effect` only when a true side effect is required.

## Routing

- Localized routes live under `src/routes/[[lang]]/`. `[[lang]]` is an optional locale prefix that defaults to `en`.
- A few routes sit at the root instead, because their URLs must be stable and locale-free: the landing page (`+page.svelte`), `/auth/callback` (the ORCID redirect target, which is in a provider allow-list), and `/sitemap.xml`.
- Dynamic segments use the project's domain identifiers: `[id]` (scholars, currencies), `[venueid]`, `[submissionid]`, `[proposalid]`.
- **`[venueid]` is not a uuid.** It is the venue's web address (`venues.slug`) once it has chosen one, and its id until then. Both are resolved in one place — [venue/[venueid]/+layout.ts](src/routes/[[lang]]/venue/[venueid]/+layout.ts) via `getVenueByPath`, which picks a column by looking at the segment; `venues_slug_check` forbids an address shaped like a uuid precisely so that stays a decision rather than a guess. The layout then **307-redirects** the id form to the address (307, not 308: a permanent redirect is cached indefinitely, and this target stops existing the moment somebody renames the venue). So every child load must take `venue.id` from `parent()` and never key a query on `params.venueid` — the columns those queries filter on are uuids, and an address reaches them as a `22P02`. The same applies to the realtime filters in the venue layout, which would otherwise silently subscribe to nothing. `NO_VENUE_ID` in [venuePath.ts](src/lib/data/venuePath.ts) is what child loads use when nothing resolved.
- Route directories may contain `+page.svelte`, `+page.ts`, `+layout.svelte`, `+layout.ts`, plus arbitrary co-located helper Svelte files (e.g. `Roles.svelte`, `NewSubmission.svelte`) when a page is too big for one file.

## UI components

[src/lib/components/](src/lib/components/) is the shared design system: `Button`, `Card`, `Cards`, `Form`, `TextField`, `Slider`, `Tag`, `Tags`, `Page`, `Nav`, `Overflow`, `Footer`, `Feedback`, `Loading`, `Dialog`, and so on. New UI should compose these rather than introducing one-off styling. One of them is not generic: `Logo` draws the brand mark with `currentColor`, and its path data is duplicated in [static/brand/logo.svg](static/brand/logo.svg) for the copies that leave the app — change the geometry in both. Components accept locale-path functions where they take user-visible text.

**A page's top follows one order**, and `Page` enforces it: the heading and its `details`,
then the `actions` snippet, then the `alerts` snippet, then the page's children. Both
snippets render in the text column even when the title is banded, so they never change the
band's height, which is `--page-header-height`. Fill them with these:

- **`Action`** is a link styled as a compact button, with an optional `group` (admin,
  editor, minter, steward) rendered as the same `Tag` a `Card` uses and an optional
  `count` badge for waiting work. A tool that acts in place, like Mark done, is a plain
  `Button` in the same row.
- **`Alert`** takes a `tone` of `problem`, `attention` or `info`, an optional `action`
  snippet and optional `children` for detail such as a list of blockers. It shares
  `Feedback`'s left rule and faded ground, so the two read as one vocabulary; `Feedback`
  stays for inline results, empty states and load errors. Render an `Alert` only under a
  condition — DESIGN.md § Interface has the rule.
- **`Tip`** has no box. A boxed tip was indistinguishable from a default `Feedback`, so
  help read as a notice and notices as help.

Three of them carry invariants worth stating alongside `Button`'s.

`Page`'s **`context`** names what the page belongs to — a venue's short name, a
scholar, a currency — for the browser tab only: `<svelte:head><title>` reads
"Submissions — ToK" while the heading reads "Submissions", since the context bar
already names the owner on the page. Its **`subtitle`** is for naming the kind
of thing a proper-named title is, and nothing else; DESIGN.md § Interface has the rule.
`page-header` and `page-title-edit` are the title's test ids.

**`TextField`** sizes itself from its own content, and **the placeholder is what it
measures when the field is empty** — a hidden ruler span holds the placeholder text and the
input takes its width. The ceiling is not the ruler, though: the input's `max-width:
fit-content` resolves against its `size` attribute, which is 20 characters unless a caller
passes one, so a placeholder longer than that is clipped with no warning anywhere —
`transactions-on-knowledge` renders as `transactions-on-know`. Keep a placeholder under 20
characters, or pass `stretch` to make the field fill its container and measure nothing.
DESIGN.md § Interface governs what a placeholder may _say_; this is what it may _be_.

One rule cuts across the chrome rows rather than belonging to any component in it:
**a box that ellipsizes cannot sit on a shared baseline while it is inline-level.**
`text-overflow: ellipsis` requires `overflow: hidden`, and an inline-level box whose
overflow is not `visible` takes its baseline from its bottom margin edge rather than from
its text (CSS 2.1 §10.8.1) — so in a row aligned on baselines it lands wherever its own
height puts it, and no value of `vertical-align` recovers it. The venue bar's name sat
3.45px below every link beside it for two commits this way, including the one named for
putting that row on one baseline. The fix is to make its parent a flex container and the
clipped box block-level, where that clause does not apply; put the flex on the element
closest to the text, because doing it a level up lands the baseline too and quietly grows
the row, and these rows' heights are the sticky offsets described under Global context.
`end2end/chrome.end.ts` asserts it by measurement — a zero-width inline probe in each box,
compared — since neither `toBeVisible` nor a screenshot at this size can see three pixels.

Its companion, learned the same way: **a row aligned on baselines cannot also centre
itself.** Baseline alignment places the group at the top of the line and gives every spare
pixel to the bottom, so a band taller than its own words — which each of these is, since
their heights are declared — sits all of them high. The venue bar's words were 5px above
centre, and the baseline assertion above passed throughout, because the row was uniformly
wrong. So a chrome band is **two boxes**: the outer one declares the height and centres its
single child, and the inner one aligns the items on their baselines and is **exactly one
line tall**, because a row left to size itself is as tall as whatever `<sub>` hangs lowest
in it and centring that box still leaves the words high. The inner row is also what
`Overflow` measures and what carries its `[data-fitting]` freeze, so moving one moves both.
The control `Overflow` collapses into sets `align-self: center` on its own wrapper rather
than on the button inside it: the wrapper is the row's flex item, and a rule on the button
centres it within the wrapper while leaving the wrapper in the baseline group, which pushes
every word in the row down by the difference between its ascent and theirs.

**`Overflow`** holds the items that do not fit a narrow chrome row, and **a measurement
decides which those are**. It began as a `max-width: 48rem` media query, which collapsed
every link at 700px although the row had room for all of them — and no one number could be
right anyway, since an admin's venue bar carries six links and a stranger's three. The
query survives only as the _server's_ guess: the browser paints the server's HTML before
any measurement can run, so without it a phone paints the whole row and then collapses it.
The arithmetic lives in [fit.ts](src/lib/components/fit.ts) rather than in the component,
because the interesting part is an off-by-one — the control that reveals the collapsed
items exists only WHEN something is collapsed, so charging for its width unconditionally
gives up an item that then sits behind a control that exists because it left.

Five things about it are load-bearing, and four were found by watching numbers rather than
by reading code:

- **One list, split.** Items arrive as data and render through one snippet into two keyed
  blocks over disjoint slices, so each exists exactly once. An inline copy plus a menu copy
  would put two elements behind every test id in the chrome.
- **The closed panel is hidden with `visibility`, not `display`**, so the items in it are
  still laid out and still have widths. That is what lets one list be split rather than
  kept alongside a hidden measuring copy.
- **The panel and the idle control are absolutely positioned**, so neither takes part in
  the row's height — and the control's width is known before it is ever offered.
- **The rows declare their height** (`--chrome-row-height`). A link and the control that
  replaces it are not the same height, so left to its content a bar measured 48px collapsed
  and 44px not — and those heights are `--nav-height` and `--page-header-height`. That is a
  vertical shift of the whole page on a resize, arriving through the component whose
  invariant is that it only moves things sideways.
- **The row stops shrinking for the length of a measurement** (`data-fitting`). Everything
  in these rows that can absorb — an area's name in the context bar, the spacer that pushes the
  account group right — grinds itself down instead of letting the row report being full,
  which is why `scrollWidth > clientWidth` is useless here. **Each call site pins its own
  shrinkables under that attribute, and one that forgets silently stops the menu working**,
  with no error and no tell at desktop width. The selectors need `:global` on the attribute
  half, or Svelte's CSS pruner drops them as unused and takes the freeze with them.

Two measurement details are easy to get wrong and were: the span of the row is taken from
its children's edges rather than from `scrollWidth` (browsers disagree about whether that
includes end padding, exactly at the boundary being decided), the walk descends through
`display: contents` wrappers (or it measures a row that contains nothing), and out-of-flow
children are excluded (or the idle control, parked at the row's end, makes a wider row
measure as needing more).

`<details>` was rejected because its content is hidden when closed and revealing it at wide
widths needs `::details-content`; a `popover` was rejected because positioning it under its
own button needs CSS anchor positioning. The tradeoff, stated rather than discovered: with
scripting off below 48rem the collapsed items cannot be reached.

`Button` carries one invariant worth stating: a button whose locale entry has a `warn` string confirms before it acts, replacing itself with a cancel/confirm pair that only commits on the second click. For the duration of an `action` that returns a promise, the primary button and both halves of the confirm pair are disabled and `act()` refuses re-entry — so the least reversible actions in the platform commit exactly once per confirmation, however many times the button is pressed. Call sites therefore do not need their own in-flight flag; `active` is for validity, not for busy-ness. Add a local flag only to change a button's label while it works (as `EditableText` does) or to gate other controls alongside it.

**The settings page picks its step from the URL hash**, using the rules in [setupSteps.ts](src/lib/data/setupSteps.ts); [Steps.svelte](src/lib/components/Steps.svelte) draws the navigation. Every step stays mounted and the others are hidden, so unsaved edits survive. The server can't see the hash, so it always renders the first step.

### Hydration failure

A component that throws while a page is hydrating takes the entire root mount down with it, and
nothing in SvelteKit catches it. There is no error page, no banner, and no console message
beyond an unhandled rejection whose production text is a bare `https://svelte.dev/e/...` URL.
What the reader is left with is whatever the server sent — complete, styled, and wired to
nothing, with `:active` still depressing buttons because that is CSS. It is the most deceptive
failure this app can produce, and a scholar spent weeks inside one, clicking a button that could
not possibly respond.

The net is an inline script in [app.html](src/app.html), and it is inline and dependency-free on
purpose: it must survive the thing that broke. `body` carries a `hydrating` class that the root
layout removes on mount; if the class is still there ten seconds later, the app never mounted,
and the script builds and shows a notice saying so.

Two better-looking approaches were measured and do not work, recorded here so they are not tried
again. A `<svelte:boundary>` around the page cannot contain a hydration-time throw in Svelte
5.57: it discards the half-hydrated DOM and renders its fallback into nothing, leaving the
document EMPTY — a blank page is not an improvement on a page that lies. That also rules out
having the watchdog merely reveal a notice the server rendered, because the failure can take
that notice with it; the element has to be built from nothing at the moment it is needed. The
consequence is the one hardcoded English string in the app: the locale arrives through Svelte,
and the whole point of the notice is that it appears when Svelte is what broke.

`kit.experimental.handleRenderingErrors` is the eventual replacement to watch, but it is built
on the same boundary mechanism, so it needs measuring before it is trusted.

## Build and release

- `npm run build` runs [scripts/maybe-updates.js](scripts/maybe-updates.js) first, which invokes `npm run updates` only when `$CI` is set. CI builds regenerate `src/routes/[[lang]]/updates/updates.json` from [CHANGELOG.md](CHANGELOG.md) via [scripts/updates.js](scripts/updates.js); local builds reuse whatever was last committed, so the file doesn't churn on every dev rebuild. Run `npm run updates` manually if you want to regenerate it locally.
- `npm run icons` rasterizes [static/brand/logo.svg](static/brand/logo.svg) into the PNGs that SVG cannot cover — the apple-touch icon (iOS ignores SVG), the favicon fallback, and the 1200×630 social card (link scrapers reject SVG). It drives Playwright's Chromium, which is the only rasterizer in the repo, and is **deliberately not part of `npm run build`**: builds run on Vercel, which has no browser installed. Run it by hand and commit the output.
- `npm run deploy` ([scripts/deploy.js](scripts/deploy.js)) fast-forwards `main` to `dev` and pushes it. The push triggers CI; CI does the actual deploy. The merge is `--ff-only` and the script refuses to run when `main` holds a commit `dev` does not, when `dev` is unpushed, or when the tree is dirty — a plain `git merge` would otherwise reconcile two diverged branches inside the commit that deploys them, sending production a tree no CI run and no staging deploy had ever seen. That is what #148–#150 set up by landing on `main` directly, and it is the failure this guard exists for.
- `package.json#version` is bumped manually as part of changelog updates.

### Branches

Work flows one way: feature branch → `dev` → `main`. `dev` is the **repository default branch**, which is what makes that the path of least resistance — a fork starts on `dev`, and a new pull request proposes `dev` as its base without anyone choosing it. `main` is the deploy target and moves only by fast-forward from `dev`.

The arrangement rests on one invariant: **`main` never holds a commit `dev` does not.** While it holds, what production receives is byte-identical to what staging ran. It was broken once, when three pull requests were opened against `main` back when `main` was the default, and the branches then carried a week of independent work each — the reconciliation, when it finally happened, conflicted in ten files across both deployed feature sets. Three things now defend it: the default branch, so mistargeting takes deliberate effort; the `base-is-dev` job in [pr-target.yml](.github/workflows/pr-target.yml), which fails a pull request that targets `main` from anywhere but `dev`; and `main-is-contained-by-dev` in the same workflow, which re-checks the invariant on every push to `main` and is silent unless it has already been broken. `npm run deploy` refuses rather than papering over it.

Two consequences worth knowing. Scheduled workflows run from the default branch, so the backups run from `dev` (see [Backups](#backups)). And the branch protection ruleset names `main` and `dev` explicitly rather than by `~DEFAULT_BRANCH`, so moving the default does not silently unprotect either.

### Deployment pipeline

Vercel's automatic git-deploys are **disabled** for `dev` and `main` (see [vercel.json](vercel.json)`#git.deploymentEnabled`). Deploys are driven by GitHub Actions instead, so a broken push never reaches hosting.

Each branch push triggers a workflow that runs jobs in this order:

```
[unit-tests, playwright, locale-validation, rls-tests, repo-checks]   ── parallel
              │
              ▼ (prod: all pass · staging: not gated)
           migrate         ── supabase db push · functions deploy
              │
              ▼
           vercel          ── vercel pull → build → deploy
```

`repo-checks` is [ci.yml](.github/workflows/ci.yml) — formatting, type checking, generated-type freshness, and `schemas/`-vs-`migrations/` drift — called by both deploy workflows. It triggers on `pull_request` on its own, but `dev` and `main` are pushed to directly, so on the deploy path it only runs because these workflows call it. Without that it never ran on a release at all, which is exactly where a stale `database.ts` or a drifted schema file would first matter.

Every job that starts Supabase first runs [reserve-ports](.github/actions/reserve-ports/action.yml), right after checkout. Supabase's ports (54320–54329) fall in the range Linux uses for outgoing connections, so a runner's own download could hold one and `supabase start` failed with "address already in use".

Migrations are applied before the Vercel deploy so schema changes are in place before the code that depends on them goes live.

All four suites also run on **pull requests**, so the branch is the first place a regression shows rather than the deploy. Playwright was the last to join them, and the reason it held out is the reason it mattered: four runners, each with a Supabase stack and a browser, versus a minute for the others. What that thrift bought was a suite whose first execution of any change was the push that deploys it — after review, on `main`, at the moment it blocks a release. It did precisely that when a `$lib` import in the Playwright helper collected zero tests on every shard: no local run could have failed on it, because it only breaks where `.svelte-kit/` has never been generated, and a developer machine always has one. A check that runs only after merge cannot block the merge. On PRs the suite is superseded by concurrency when a branch is pushed again, and skipped on forks, which cannot read `TEST_ENV`.

Two steps run immediately before `supabase db push`, because a bad migration is the likeliest cause of data loss and the one moment you know is coming. The first records the append-only watermarks into the job summary, which makes "restore to just before the deploy" a precise instruction — wall-clock cannot express it when a deploy and user activity interleave. The second refuses to push when production carries migrations this repository does not, so a hand-applied change is reconciled rather than silently overwritten. It also refuses when it cannot read production's migration history at all, so a change in the CLI's output format stops the deploy rather than disabling the guard.

- `main` → [.github/workflows/production.yml](.github/workflows/production.yml) deploys to Vercel **production** against the production Supabase project. Here `migrate`/`vercel` **gate on the tests** — if any test fails, neither the migration nor the deploy runs.
- `dev` → [.github/workflows/staging.yml](.github/workflows/staging.yml) deploys to a Vercel **preview** environment against the staging Supabase project. Staging is a throwaway test target, so its deploy is **not gated** on the tests: they still run in parallel for signal, but a red e2e/unit/rls run won't block the preview (it keeps deploys fast and lets the slow e2e suite finish out-of-band). The gate is what keeps a broken change from reaching `main`/production.

Required GitHub secrets: `SUPABASE_ACCESS_TOKEN`, `STAGING_DB_PASSWORD`, `STAGING_PROJECT_ID`, `PRODUCTION_DB_PASSWORD`, `PRODUCTION_PROJECT_ID`, `TEST_ENV`, `VERCEL_TOKEN`, `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID`. Per-environment runtime config (Supabase URL, anon key, Resend key, etc.) lives in Vercel's environment variable settings and is pulled at build time by `vercel pull`.

## Change history

Two append-only logs record what changed and why: [token_events](supabase/schemas/token_events.sql) for the token economy, and [audit_log](supabase/schemas/audit_log.sql) for everything else. They share their design — trigger-captured, foreign-key-free, append-only by trigger, invisible to the API, absent from realtime — and differ only in shape.

### token_events

An append-only record of every change of token ownership. It exists because neither of the two tables that look like they should provide one actually does.

`public.tokens` is the **state**: one row per token, and a transfer is an in-place `UPDATE` of its `scholar`/`venue` columns. It has no `created_at`, no history, no versioning — so once ownership is overwritten the previous owner is gone from the database entirely. Balances are `count(*)` over that table, which means the current balance is the only thing the schema knows.

`public.transactions` looks like the ledger and is not. Nothing derives from it and it derives from nothing: it has no amount column (the amount is `cardinality(tokens)`), its `tokens` array is rewritten from placeholder UUIDs to real ids on approval, and it records an _assertion_ about who paid rather than an _observation_ of what moved. It stays in step with reality only by convention inside the RPCs.

`token_events` is the observation. Four decisions shape it:

- **Capture is a trigger on `tokens`, not logging inside the RPCs.** A trigger sits below RLS and below the RPC boundary, so it catches every path — the RPCs, a direct PostgREST write, a `service_role` script, manual psql surgery during an incident, and a restore. Logging inside the RPCs would require believing every write goes through them, which is exactly the belief that proved false when `tokens` turned out to be directly writable from the browser. Completeness by construction is the point.
- **Attribution flows through the `app.txn` GUC.** Each RPC publishes the relevant transaction id immediately before touching `tokens` and clears it immediately after, so `select count(*) from token_events where op = 'move' and txn is null` is **zero in a healthy system**. Anything else is value that moved with no transaction explaining it. Clearing matters as much as setting: without it, an unattributed write later in the same database transaction would silently borrow the previous id and the alarm would read clean while being wrong.
- **No foreign keys**, deliberately. A log constrained by the rows it describes cannot outlive them, and `scholars.id` cascades from `auth.users` — so an accidental account deletion would delete the evidence of itself. FK-free is what lets the log survive a cascade and what lets a reconciler _detect_ one.
- **Append-only is enforced by a trigger, not RLS**, because `postgres` and `service_role` bypass policies and are exactly who would be at the keyboard during an incident. The single sanctioned mutation is erasure, which nulls `scholar`/`prev_scholar`/`actor` under an explicit `app.erasure` flag and leaves the movement intact, so balances stay reconstructible after a scholar exercises their right to be forgotten.

`tokens_as_of(timestamptz)` replays the log to reconstruct ownership at any past instant. Diffing it against `tokens` turns "we discovered on Thursday that Tuesday's deploy corrupted balances" into a targeted repair instead of a restore that discards two days of legitimate work. **Mind the clock**: `token_events.at` is `clock_timestamp()`, which advances during a transaction, while `now()` is transaction _start_ time — so `tokens_as_of(now())` called from inside the transaction that just wrote events silently omits them. The argument defaults to `clock_timestamp()` for that reason; pass an explicit timestamp only when you mean the past.

The table is **not** in the `supabase_realtime` publication — a 500-token mint would fan 500 rows out to every connected client, each firing `invalidateAll()` — and it is readable only by `service_role`. Historical token ownership is not exposed anywhere in the product, and would leak reviewing activity that venue anonymity settings exist to protect.

Behaviour is covered by [supabase/tests/invariants/token_events.sql](supabase/tests/invariants/token_events.sql), which asserts the properties the design rests on against real RPC calls: capture, attribution, that a deliberate out-of-band write shows up unattributed, that `tokens_as_of()` reproduces `tokens` exactly, and that each token's chain of previous owners is unbroken.

### audit_log

`orcid_profiles` is deliberately **not** audited — see ORCID profile mirror above for why a
derived table whose claim stamp changes on every refresh is the wrong thing to copy whole
rows of into the most sensitive table in the schema.

The general counterpart, covering the 15 mutable state tables plus `transactions`. Each row holds the whole `before` and `after` as `jsonb`, the acting scholar, and the transaction id that wrote it. Two things motivate it:

- **Forensics.** `venues.admins`, `currencies.minters`, and `scholars.steward` are privilege-bearing columns edited by read-modify-write on an array — lossy under concurrency and invisible afterward. Nothing else can say when someone gained admin on a venue, or who granted it. `transactions` is included for the same reason: the row records who _declined_ a transaction but never who approved it. `scholars.steward` now has that history, and gets it for free: `set_steward` needs no auditing code of its own, because `log_audit_event` records `auth.uid()` — the **caller**, since `SECURITY DEFINER` changes the current user but not the JWT claim. The pgTAP suite asserts the attribution explicitly, that being the most plausible way the feature could quietly lose its trail while still appearing to work.
- **Recovery point.** Without PITR, a nightly dump means up to 24h of loss. Replaying `after` in `seq` order lets a restore catch up from the dump instead, and ordering by `seq` respects foreign-key causality for free, because the original writes did.

Four tables are excluded deliberately: `tokens` (covered by `token_events` in a shape ~4× smaller, and it is the highest-volume table in the schema), `emails` (already immutable, and auditing it would store every rendered message body twice), `email_verifications` (holds a sha256 token hash — copying a credential-like value into a longer-lived table widens its exposure for nothing), and the two logs themselves. `submission_drafts` is left out too, because only its writer may read a draft and it must be possible to delete one for good. So are `submission_people` and `submission_answers`: co-authors' contact details and authors' answers must be deletable too. `author_invitations` is left out for the same reason as `email_verifications`, and `author_change_requests` because its lists hold co-authors' addresses.

Whole-row payloads rather than deltas, because replay is then an upsert rather than a merge, and correctness matters more than storage at this volume. **No-op updates are skipped** — the app calls `invalidateAll()` after every write and several components re-save unchanged values, which is the difference between a usable log and noise.

One consequence worth holding onto: because the payloads are whole rows, this table contains scholars' contact emails and the bodies of author thank-you notes, making it strictly more sensitive than any single table it records. `forget_scholar()` will have to scrub here as well as in `token_events` and `transactions`.

### reconcile_ledger

The logs make corruption _findable_; [reconcile_ledger()](supabase/migrations/20260808010000_reconcile_ledger.sql) makes it _found_. It records every run in `public.reconciliations`, and on failure raises a warning into the Postgres log and mails the steward inbox.

It runs on **two** schedules ([20260830030000](supabase/migrations/20260830030000_bounded_reconcile_ledger.sql)), because three of its checks scan the entire history of the token ledger and that history only grows: `replay_mismatches` does a `distinct on` over every `token_event` ever recorded, `chain_breaks` runs a window function over the same, and `dangling_token_refs` unnests every approved transaction's token array — one row per token ever moved. Left unbounded, the tool for detecting corruption is the tool that stops finishing once there is enough production to have corruption, and a cron job that times out fails silently: no row, no mail, no alarm.

So `reconcile_ledger(_since timestamptz)` bounds those three, and the nightly 22:15 run passes a 30-day window. That alone would leave a hole — the window keys on a token having _moved_ recently, and the corruption these checks look for is a write that escaped the logging trigger, which by definition leaves no event behind, so a token last touched a year ago and quietly altered today would never enter the window. The unbounded run therefore still happens, weekly at 03:45 Sunday. It is allowed to be slow; it is not allowed to be absent. `conservation_violations` is deliberately **not** bounded on either schedule: it compares current state against the transactions that produced it, so it is O(the economy) rather than O(its history), and it is the check that catches a lost or duplicated payment. Each run records its own `duration_ms`, so the trend is visible before it becomes an outage.

Six checks decide `ok`, and each answers a question nothing else in the schema can:

| Check                      | Catches                                                                                                                                                                       |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `unattributed_moves`       | Value that moved, or was destroyed, with no transaction explaining it — a bug, a careless migration, or someone moving balances by hand                                       |
| `replay_mismatches`        | The ledger no longer reproduces `tokens`                                                                                                                                      |
| `chain_breaks`             | A write that escaped the trigger, or a partial restore. Invisible to a state comparison, because the end state can still look right                                           |
| `placeholders_in_approved` | An approved transaction still holding null-UUIDs: an amount recorded for a movement that never happened                                                                       |
| `dangling_token_refs`      | An approved transaction citing a token that vanished without a recorded burn, or is in another currency                                                                       |
| `conservation_violations`  | The two narratives disagreeing holder by holder — computed only when provenance is clean, since unexplained tokens would otherwise produce drift check 1 has already reported |

**Burns.** Until currencies could be exchanged and merged ([#34](https://github.com/reciprocalreviews/reciprocalapp/issues/34), [#35](https://github.com/reciprocalreviews/reciprocalapp/issues/35)) nothing destroyed a token, and these checks assumed nothing would. [20261220010000](supabase/migrations/20261220010000_ledger_burns.sql) is the groundwork, and converts nothing itself. `tokens_as_of` drops a token whose last event is a burn, where it used to return a row owned by nobody, and `dangling_token_refs` accepts a token burned in the transaction's currency. A burn is recorded as a transaction with a source and no destination: `transactions.exchange` names the rate or merger it is half of, `check_to` allows a missing destination only when it is set, and clients have no INSERT grant on it, so a burn cannot be forged. `private.flow_class` classes those rows by that column before reading any shape. `_require_live_currency` refuses a currency that is being merged (RR035) or has been (RR034), and `mint_tokens`, `_move_tokens` and `approve_transaction` call it. Three writes were closed with it: minters update only a currency's name, description, minters and target; `exchanges` is written only by definer functions; and a trigger refuses a change to `venues.currency` (RR037) unless a merger sets `app.merger`. `venues` UPDATE is granted column by column, leaving out `currency`, so the trigger is a second guard. `mint_tokens` also refuses a venue on another currency (RR036). [burns.sql](supabase/tests/invariants/burns.sql) asserts all of it.

Two further signals are **advisory** and deliberately do not flip `ok`: `unattributed_mints` and `orphan_proposals`. Both are real signal in production and should be zero there, but [supabase/seed.sql](supabase/seed.sql) inserts tokens directly, so every development and CI database carries `unattributed_mints` permanently. `orphan_proposals` is the softer case: the seeded proposal now ships with supporters, so a freshly reset database reports zero — but [proposalLifecycle.end.ts](end2end/proposalLifecycle.end.ts) creates proposals the suite never supports, so any database a Playwright run has touched still has some. Advisory is still the right treatment for both. Folding them into `ok` would make the check red everywhere and therefore ignored — which is the failure mode a monitoring check is most prone to.

Each check is covered by [supabase/tests/invariants/reconcile_ledger.sql](supabase/tests/invariants/reconcile_ledger.sql), which breaks the invariant deliberately and asserts the count moves. A checker that returns `ok` regardless is worse than none, because it actively reassures.

Conservation is also callable on its own, as [`public.conservation_violations(_currency)`](supabase/schemas/reconciliations.sql). Two reasons. It **reads**, where `reconcile_ledger()` writes a `reconciliations` row and mails the stewards — so the obvious way to look at a failing economy used to make the record of it worse and send another email to the people already reading the first. And it takes a currency, which is what lets the invariant be tested at all: `seed.sql` creates tokens with direct INSERTs, so every development and CI database permanently has `unattributed_mints > 0` and check 6 **skips**. The check was real, the alarm was wired, and until [supabase/tests/invariants/conservation.sql](supabase/tests/invariants/conservation.sql) nothing had ever executed the query outside production.

**The 2026-08-30 incident.** Two `ReconciliationFailed` emails arrived that day, at 03:45 and 22:15 UTC, each reporting `conservation violations: 1` and nothing else. They were **one** violation seen twice: `_since` bounds checks 2, 3 and 5 and never check 6, so the Sunday unbounded run and the nightly bounded one compute conservation identically. Worth knowing before treating a second email as an escalation. That the count was a _number_ rather than the string `skipped` was itself the evidence that narrowed it — check 6 runs only when `unattributed_moves` and `unattributed_mints` are both 0, so every token in production was created and moved under an attributed transaction, and with replay, chain, dangling and placeholder checks all clean, nothing had escaped the trigger or been altered by hand. What was left was precise: tokens **created** inside an operation that recorded only a **movement**. The cause was the two shortfall-mint paths described above. The check caught a defect nothing else could, and it caught it precisely _because_ the attribution code was correct enough to let it run.

### Scheduled jobs

The ORCID mirror deliberately adds **no** job here. Refreshing is driven by reads — a page
that renders a scholar asks for a refresh afterwards, and the claim's cooldown bounds how
often that can reach ORCID — plus `backfill_orcid_profiles` for the initial population,
which a steward runs and re-runs until it returns 0. A sweep would burn the daily budget on
accounts nobody is looking at, and would be one more thing a restored database could fire at
the outside world.

Nine `pg_cron` jobs now run: `remind-daily` at 22:00 UTC, `reconcile-ledger` at 22:15, `reconcile-ledger-full` weekly, `reconcile-email-delivery` every five minutes at :03 past, `volunteer-digest-weekly` every five minutes from 12:00 to 15:55 UTC on Mondays (the same `remind` function, told which job by its body, with an explicit 145-second pg_net timeout), `volunteer-digest-backlog` at 16:00 UTC on Mondays, and `currency-digest-monthly` hourly from 13:00 to 16:00 UTC on the 1st (also `remind`, body `{job: 'currency-digest'}`; the later runs are retries, and `currency_digests` stamps make them no-ops for anyone reached), and `continue-mergers` every minute (`continue_mergers()`, which returns at once unless a merger is under way), and `balance-snapshot` at 00:05 UTC on Mondays (`take_balance_snapshot()`) — staggered so they never contend. Both live in `cron.job`, which is **cluster state outside every schema dump** — captured separately by [dump.sh](supabase/dr/dump.sh) into `cron.json` and by `quarantine.sql` before a restore. That is not theoretical: `remind-daily` was silently lost once by a `supabase db diff` run (see `supabase/migrations/20260517230819_restore_remind_cron.sql`).

## Data rights

`export_scholar_data` includes the ORCID mirror, and `forget_scholar` deletes it. The delete
is explicit and has to be: the foreign key is `on delete cascade`, but erasure **anonymises
the scholar row in place rather than deleting it**, so no cascade ever fires — the same
reason `email_verifications` is deleted by hand there. Two guards stop a refresh claimed
moments earlier from writing the row back afterwards: `claim_orcid_refresh` skips a scholar
with a null iD, and the edge function re-reads `scholars.orcid` before writing and skips one
whose iD has changed or gone.

The terms page has promised data portability and erasure since it was written; [20260808050000](supabase/migrations/20260808050000_erasure_and_export.sql) is the machinery behind them.

**Export** is `export_scholar_data()`, served as a download by [scholar/[id]/export/+server.ts](src/routes/[[lang]]/scholar/[id]/export/+server.ts). Authorization lives in the function rather than the route — `SECURITY DEFINER`, checking `auth.uid()` and letting a steward through for a request that arrives out of band — so a future CLI or support script cannot reach the data by going around the endpoint. The token history it includes is only possible because of `token_events`; before the ledger there was no record of where a scholar's tokens had been. Drafts are the exception to the steward's access: `submission_drafts` is null unless the caller is the person exported. `authorship` holds the scholar's own entries in `submission_people`, matched by account or address, never a co-author's; `submission_answers` holds the answers on papers they wrote. `author_change_requests` holds the requests they made, without the author lists.

**Erasure is anonymisation in place, and that is forced by the data rather than chosen for convenience.** Twenty-one tables reference `scholars(id)`, among them `transactions.creator`, which is `NOT NULL`. A scholar's participation is woven into other people's records: the transaction that paid a reviewer, the submission with co-authors, the thank-you note someone else received. Deleting the row would either fail on those constraints or destroy records belonging to other people. So the row survives as an anonymous tombstone — name, email, ORCID, free-text status, and the `auth.users` identity behind it are destroyed, and what remains is a uuid referring to nobody. That is what the terms already call transaction records being "de-linked". Where a co-author listed them by address rather than account, `forget_scholar` blanks the entry in `submission_people` so the other authors keep their order, and removes them from anyone's drafts. It also redacts every invitation sent to their address or answered with their account, whose emails are attributed to nobody, and deletes the invitations. Their entry in every `author_change_requests` list is blanked, along with the reason on any request of their own.

**Erasure destroys the privilege along with the identity.** `forget_scholar` also clears `steward`, which it did not originally do. A tombstone that stayed a steward appeared on the public `/about` list as "anonymous" and still satisfied `isSteward()` — untidy on its own, and actively dangerous once `set_steward` existed, because a uuid nobody can sign into would have satisfied the last-steward guard and let the last real steward be demoted while nobody remained who could act. The fix lives in `forget_scholar` rather than in `set_steward` because [config.toml](supabase/config.toml) declares `schemas/scholars.sql` first and `schemas/erasures.sql` last, and a schema file may only reference tables declared above it.

The consequence is that the last steward can lock the platform out by erasing themselves, and `erase_scholar` is deliberately left unguarded against it: the right to erasure is an unconditional promise ([DESIGN.md](DESIGN.md)), and subordinating it to an operational convenience would be the wrong trade. `service_role` keeps table-level UPDATE on `scholars`, so recovery is a psql prompt away — which is the sort of thing to know before it is needed rather than after.

Two things are deliberately **not** erased:

- **The ledger's ownership columns.** An earlier sketch proposed nulling `token_events.scholar` and `prev_scholar`. Doing so would corrupt the ledger outright: `tokens_as_of()` reconstructs ownership from exactly those columns, so the most recent event for each of the scholar's tokens would claim no owner, `reconcile_ledger()`'s replay check would fail, and the tokens would become unexplainable. They hold uuids, which refer to nobody once the tombstone is scrubbed. Only `actor` is nulled.
- **The tokens themselves.** They are currency rather than personal data, and moving them would silently change a venue's reserve.

Every erasure is recorded in `public.erasures`, which has no foreign key to `scholars` so it outlives the row it names and survives a restore that predates it. Re-applying that list is a mandatory step of every restore.

## Backups

The database is dumped nightly at 08:00 UTC by [.github/workflows/backup.yml](.github/workflows/backup.yml) to S3-compatible object storage we control, independent of Supabase. **These run from `dev`**, not from `main`: GitHub fires `schedule` triggers only from the repository's default branch, and the default is `dev` (see [Branches](#branches)). So an edit to a backup workflow takes effect on the real nightly backup as soon as it lands on `dev` — before the release that would carry it to `main`. Nothing else in the repository behaves that way; treat these three files as production code wherever they sit. [RECOVERY.md](RECOVERY.md) is the operational document — provisioning, verification, and (from the next phase) the restore runbook. The mechanics live in [supabase/dr/dump.sh](supabase/dr/dump.sh), which is a standalone script rather than inline workflow steps so the nightly job, the pre-migration snapshot, and the rehearsal drill all capture byte-identical artifacts, and so it can be run from a laptop during an incident. The DR scripts pull their images through [supabase/dr/images.sh](supabase/dr/images.sh) with retry and backoff across ECR Public, `mirror.gcr.io`, and Docker Hub, and in CI the [dr-images](.github/actions/dr-images/action.yml) action loads them from the Actions cache first, so a registry throttle on a shared runner IP doesn't fail a scheduled run.

Four decisions worth knowing before touching any of it:

- **`pg_dump`, not `supabase db dump`.** The latter is scoped to the schemas it knows about, and this database is not restorable without `auth`: `public.scholars.id` references `auth.users(id) ON DELETE CASCADE`, so a `public`-only dump restores into a project with zero scholars. Custom-format archives are used throughout so a restore can be surgical (`pg_restore -t submissions`) instead of all-or-nothing.
- **Encryption is `age` in public-key mode.** Only the recipient's public key is in the repo; the private identity is held offline. The property that matters is that **CI can write backups but cannot read any backup, including the one it just made** — a compromised `GITHUB_TOKEN` yields nothing. `dump.sh` deletes its whole output directory if it fails before encryption completes, and the workflow independently refuses to upload anything that isn't `.age`.
- **Two pieces of state live outside every schema dump** and are captured on purpose: `cron.job` (exactly how `remind-daily` was silently lost once — see `supabase/migrations/20260517230819_restore_remind_cron.sql`) and the _names_ of the vault secrets. Vault **values** are never captured; they are set by hand on hosted projects and belong in a password manager, not in an artifact CI can write.
- **Erasures must be re-applied after every restore.** A backup taken before someone asked to be forgotten still contains them, so a restore quietly recreates data the platform said it had destroyed — a broken promise created by the recovery itself, and one nobody would notice. [reapply-erasures.sql](supabase/dr/reapply-erasures.sql) replays `public.erasures` over the restored database; it is safe to run repeatedly, because `forget_scholar` only ever removes.
- **The manifest is what makes a restore checkable.** It records exact per-table row counts, the `auth.users` count, append-only watermarks — which populate for `token_events`, `audit_log`, and `transactions.seq`, so a backup states exactly how far each log had advanced, the value a replay-forward restore keys off — the applied migration list, extensions, the realtime publication membership, the RLS policy count, and a SHA-256 of every artifact. A restore that doesn't match it is a failed restore. It is written defensively, so the columns the ledger phase adds appear automatically and their absence today is not an error.

Restores are scripted rather than improvised. [supabase/dr/quarantine.sql](supabase/dr/quarantine.sql) neutralizes the three ways a restore reaches real people — the `emails` send trigger, the `remind-daily` cron job, and the realtime publication — and records what it changed so [rearm.sql](supabase/dr/rearm.sql) can reverse it from captured state rather than a hardcoded list that goes stale. [drill.sh](supabase/dr/drill.sh) restores a real backup and asserts the result against the manifest, and [.github/workflows/backup-drill.yml](.github/workflows/backup-drill.yml) runs it monthly.

The first drill found something worth knowing: **a bare Postgres database is not a valid restore target.** Restoring into one succeeded, matched every row count, and silently produced a database with 29 of 71 RLS policies missing, because every policy calls `auth.uid()` and the `auth` schema did not exist. Row counts alone would have called that a success. `drill.sh` now refuses such a target up front. The operational consequence is in [RECOVERY.md](RECOVERY.md); the architectural one is that this schema is not portable to plain Postgres — it depends on Supabase's `auth` schema at the policy level, not merely at the application level. It depends on that schema structurally too: `on_auth_user_created` is a trigger on `auth.users` running a `public` function, so no schema-scoped dump carries it, and a restore without it leaves every subsequent sign-up with no `scholars` row. [dump.sh](supabase/dr/dump.sh) captures such triggers explicitly for that reason.

Point-in-time recovery is **not** enabled. Instead the append-only logs do the same job for a fraction of the cost, which is what they were built for: [tail.sh](supabase/dr/tail.sh) exports `audit_log` and `token_events` hourly — a few kilobytes, because they are the only tables a restore needs to catch up on — and [replay.sql](supabase/dr/replay.sql) applies them over a restored dump via `replay_audit_log()`. That takes the recovery point from **24 hours to roughly one**, and it is demonstrated rather than assumed: restoring a nightly dump alone loses the changes made after it, and replaying the tail brings them back to exactly the prior state.

One ordering rule matters enough to state here. **Replay must happen before anything else writes, including before re-arming.** `seq` is an identity column, so after a restore it resumes from the restored maximum and any intervening write takes the very numbers the tail is carrying; deduplicating on `seq` would then discard the tail's real rows as duplicates. `rearm.sql`'s reminder stamping is enough to trigger this, and did on the first test — the replay reported success having applied the wrong rows. `replay.sql` now refuses to run when `audit_log` has moved past the watermark.

## Testing

`orcidProfile.ts` and `orcidProfileView.ts` are on the extracted-pure-logic list, which is
what that list is for: the first parses ORCID's nested JSON against committed fixtures
captured once from the live API, and the second owns the line-joining and the
`hasAnything` predicate that decides whether a section renders at all. Neither touches the
network. `supabase/tests/rls/orcid_profiles_rls.sql` proves the table is unwritable by every
client role including the scholar's own, `rpc/orcid_refresh_rpc.sql` covers the claim and
the cooldown, and `invariants/erasure.sql` covers the delete that no cascade would perform.

- **Unit.** Vitest, node environment, no DOM. Files matching `src/**/*.unit.ts`, co-located with the module under test. Run with `npm run test:unit`.

  There is no component-testing setup, and the unit layer is not the place to re-test what the pgTAP suites and Playwright already cover. Its job is the pure logic in between — which means logic has to be **reachable** to be tested, and most of the interesting rules used to live inside `.svelte` files where nothing could import them. So the sort/filter and validation rules are extracted into plain modules that the components then import: [sortSubmissions.ts](src/lib/data/sortSubmissions.ts) (search matching, the author-visibility gate, payment status, the sort pipeline), [sortAssignees.ts](src/lib/data/sortAssignees.ts) (assignee and volunteer ordering), [charges.ts](src/lib/data/charges.ts), [bulkImportRows.ts](src/lib/data/bulkImportRows.ts), [columnMapping.ts](src/lib/data/columnMapping.ts) (matching a CSV's own headers to the importer's fields), [matchPersonName.ts](src/lib/data/matchPersonName.ts) (resolving a written name to one of a venue's volunteers), [volunteersView.ts](src/lib/data/volunteersView.ts) (the volunteers list's search, how its expertise keywords are ranked, and the order its rows appear in), [trackRecord.ts](src/lib/data/trackRecord.ts) (whether a journal title is one of a venue's relevant venues, and the track record tier it gives a volunteer), [toCSV.ts](src/lib/data/toCSV.ts), [canViewSubmission.ts](src/lib/data/canViewSubmission.ts), [inviteList.ts](src/lib/data/inviteList.ts) (what a comma-separated list of addresses, ORCID iDs, and names currently matches, which entries are still waiting on an answer, and which entry a chosen scholar came from), [postgrestFilter.ts](src/lib/data/postgrestFilter.ts) (quoting a value into a filter built as a string), and [interpolate.ts](src/lib/locales/interpolate.ts) — the last being the single substitution pass every user-visible string goes through. Each takes its page's reactive reads as an explicit context argument (including `now`, so time-dependent rules are deterministic) rather than closing over them. When adding logic to a component that has a rule in it — an ordering, a permission, an arithmetic — put the rule in a module and let the component call it.

- **Integration.** Playwright, Chromium only. Files in `end2end/`. Run with `npm run test:end` — it brings up its own stack via `emu` (`sync` → `build` → `start:test` → `preview`), so no manual setup is needed. `start:test` deliberately excludes the edge runtime: nothing in `end2end/` needs it, because every email assertion reads the `emails` table directly with the `sql()` helper (the verification token is pulled out of `emails.args`) rather than a delivered message, and `send_email()`'s pg_net POST is best-effort and swallows its own failure. **CI and local run the identical command**, which is what stops the two from drifting — they used to differ, and the local variant chained `npm start`, whose trailing `supabase functions serve` blocks forever, so `vite preview` never started and the suite timed out after ten minutes while CI stayed green. If you want mail logged to the console while developing, run `npm start` in a separate terminal.
- **Asserting that a page is alive.** There is no component-testing setup, so the guard against a
  page that renders but never mounts is an end-to-end one, and the assertion is
  `await expect(page.locator('body')).not.toHaveClass(/hydrating/)`. It is deliberately
  message-independent — Svelte's production error text is a bare URL — and it is the same
  signal the watchdog in [app.html](src/app.html) reads. `end2end/orcid.end.ts` pairs it with a
  click that has to reach a confirm step, because the class going away only proves the root
  mounted, not that the handlers below it are attached.
- **Combined.** `npm test` runs end2end, then unit, then the pgTAP suites — all three against the one local database, in that order. That is why an e2e test that corrupts shared state is not a local problem: it is the next suite's failure. See the token-ledger rule below.
- **What gates a pull request.** `ci.yml` (formatting, type checking, generated types + schema drift), `rls.yml` (all pgTAP), `vitest.yml`, and `locales.yml`. The last two were `workflow_call`-only and so ran first on the push to `dev` — i.e. after review had already passed, which meant a unit test could not actually block the change it was written for. Neither needs Supabase or a browser, so gating on them costs about a minute. Playwright still runs only on the push to `dev`, where the shard matrix is worth its runtime. [pr-target.yml](.github/workflows/pr-target.yml) also runs, but only for pull requests proposing to change `main`; it is not a required check, because a ruleset that requires one requires it of direct pushes too, and `npm run deploy` pushes the release commit to `main` directly.

E2E specifics:

- **Shared seed, shared helpers.** All specs share the one Supabase DB seeded by [supabase/seed.sql](supabase/seed.sql); use the `SEED` constants and `sql()` helper from [end2end/test-utils.ts](end2end/test-utils.ts) rather than re-declaring UUIDs or `psql` wrappers. This covers the seed's **user-visible text** as much as its ids: a spec that types a scholar's name or a submission title into a filter has quietly made the seed's prose part of the contract, and then the local database cannot be made more legible without a red suite to wade through first. No scholar name, submission title, manuscript ID, venue title, currency name or mirrored ORCID string appears as a literal in `end2end/` — each comes from `SEED`, so rewriting the seed's copy is a one-file edit. Where a spec depends on a fragment's _matching behaviour_ rather than its spelling (one that picks out exactly one scholar, one that is deliberately ambiguous), `SEED.filters` names it for the behaviour and documents the property, so a rename is re-checked rather than blindly pasted. Restore any shared row you mutate (usually in a `finally`). [end2end/global-setup.ts](end2end/global-setup.ts) resets the DB before each local run, so no manual `npm run reset` is needed.
- **Never write `public.tokens` directly.** Move value the way the app does — `mint_tokens`, `transfer_tokens`, `approve_transaction` — calling them as a particular scholar with `asScholar()` from [end2end/test-utils.ts](end2end/test-utils.ts), which supplies the `request.jwt.claims` those RPCs read through `auth.uid()`. A trigger logs every write to that table into `token_events`, so a raw `insert` is an unattributed mint and a raw `delete` logs a burn, which the ledger checks report as a burn no transaction accounts for. Neither breaks a Playwright assertion, which is exactly the problem: for a while three fixtures did this and `npm test` failed four pgTAP invariants on a clean tree, one suite later, on a database CI never assembles ([#152](https://github.com/reciprocalreviews/reciprocalapp/issues/152)). [end2end/global-teardown.ts](end2end/global-teardown.ts) now runs the replay diff and the unattributed-move count after every suite and fails the run, so the next one is caught where it happened rather than two suites downstream.
- **Hydration barrier.** Keep `waitForLoadState('networkidle')` before a Svelte interaction (card-expand click, bound `fill`) — on this SSR app the page looks ready before handlers are wired, so an early click is silently dropped. Only safe to drop before a pure assertion.
- **Auth** in tests uses a local-only email+password grant against the seeded users (`login()`/`logout()` in [src/routes/login.ts](src/routes/login.ts)); the seed gives every user a known password. The dev sign-in forms render only when `PUBLIC_SUPABASE_URL` points at a local stack — **not** merely when `PUBLIC_ENV !== 'prod'`. Staging is non-prod but points at a hosted project, and it is the one environment that can validate custom OIDC before production, so it must exercise the real ORCID path rather than a mock (and not accumulate throwaway `@orcid.example` users). ORCID custom OIDC can't run in local Supabase, so the real redirect/callback is exercised only in hosted staging against the ORCID sandbox. Behind the same gate, the login page offers three things, in the order you reach for them. A **table of the seeded scholars** — name, address, and what each can do (steward / venue admin / currency minter) — for one-click sign-in, so exercising a flow as a particular scholar doesn't mean opening `seed.sql`. The seed holds two dozen of them, so the ones carrying a capability are floated to the top and the rest keep the query's alphabetical order beneath: nearly every flow worth exercising locally begins as a steward, an admin or a minter, and at this length the alphabet buries them. The shared password lives in [src/lib/auth/devPassword.ts](src/lib/auth/devPassword.ts) so the page and the Playwright helper cannot drift; it is not in the helper itself because that module imports `@playwright/test` and the application must not pull test code into its bundle.

  The helper reaches that file by a **relative** path rather than the `#lib` import, and has to. Everything else in `src/` is loaded by Vite, which resolves the `#lib`, `#data`, `#routes`, and `#locales` subpath imports declared in `package.json`; this one module is loaded by Playwright through Node, which knows nothing about them. Playwright can map an alias, but only from the `paths` in the tsconfig SvelteKit generates — a file that does not exist in a fresh checkout, and that it reads once when the process starts. `emu` runs `svelte-kit sync`, but as the `webServer` command, which is far too late. So the alias worked on any machine that had ever run the dev server and failed everywhere else, including every CI runner: all four shards collected zero tests and the deploy never reached `migrate` or `vercel`. It is the one file in the repo where an alias is a liability rather than a convenience. (This was written against SvelteKit 2's `$lib`. Since SvelteKit 3, `#lib` is a `package.json` subpath import that Node resolves on its own, so a bare-Node loader may now manage it; switching would need a Playwright run on a fresh checkout to prove.)

Below it, the **email + password form**, kept because two kinds of account are unreachable from the table, and kept _visible_ for a third reason. The table signs in with `scholars.email`, which is a _contact_ address rather than the auth identity: the seed sets both alike, but a scholar who later verifies a different address can no longer be signed in this way (each row shows the address it will use, so this is visible rather than mysterious), and a scholar created by the control below has no contact address at all and so never appears. As for visibility — `gotoLogin()` waits for `email-input` to be _visible_ as its hydration barrier, and `login()` fills it, so putting the form inside a collapsed `Card` would add an expand click to the critical path of all 69 `login()` calls and 17 `logout()` calls. Tidiness on a dev-only page does not justify that.

Last, and deliberately last, the **create-a-scholar** card. It is not a sign-in: `signInWithMockORCID` calls `signUp`, which fires `handle_new_scholar` and produces the null-email first-run state — the only way to reach onboarding, since every seeded scholar already exists. It sat at the top of the page for a while, labelled as an ORCID sign-in, which read as the primary way in and made the two controls below it look redundant.

- **New-account onboarding** is seen locally via a dev-only **mock** ORCID sign-in: off-production the login button calls `SupabaseAuth.signInWithMockORCID()`, which does a client `signUp` (local `enable_signup` on, `enable_confirmations` off → immediate session) with the ORCID iD/name in user metadata, so `handle_new_scholar` creates a scholar with `orcid`/`name` and a null email — the same state a real first sign-in produces. It is never rendered in production.
- **CI** ([.github/workflows/playwright.yml](.github/workflows/playwright.yml)) shards across a runner matrix (`--shard`), each shard its own fresh Supabase. Resize via `SHARD_TOTAL` + the `matrix.shard` list (keep in sync); floor is per-runner setup + the slowest single file. Supabase images are cached; `merge-reports` stitches shard blobs into one HTML report on failure; `retries: 2`.

## Local development

```sh
npm install
npm run start       # supabase start (skips storage, imgproxy, logflare, supavisor, vector) + serves edge functions
npm run dev         # Vite dev server
npm run reset       # supabase db reset + regenerate src/data/database.ts
npm run check:now   # one-shot svelte-check
npm run locale      # validate locales
npm run stop        # supabase stop
```

`.env` (gitignored) supplies `RESEND_API_KEY` and any other secrets. Without it, the `resend` function logs to the console rather than sending mail, which is the intended local-dev behavior.
