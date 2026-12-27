# Recovery

How Reciprocal Reviews' data is backed up, and how to get it back.

The token economy is not a cache. A scholar's balance is reviewing labor they
actually performed, and there is no upstream system it can be re-derived from —
if it's gone, it's gone. This document is what stands between an incident and
that outcome.

> **Status.** The nightly off-platform backup is in place, and the restore
> procedure below is written and its scripts tested — `quarantine.sql` and
> `rearm.sql` have been exercised against a live database and verified to
> neutralize and restore every control they touch. A backup has now been
> **restored end to end and verified against its manifest** — see
> [Drills](#drills) for the measured time and, importantly, what that number does
> and does not cover. What has **not** happened yet is a rehearsal against a
> _hosted_ project, which is where provisioning, the vault, and edge function
> deploys get exercised. See [Scenarios](#scenarios) for which situations need a
> restore at all — several do not.

---

## What you can currently recover from

|                                        | Covers                                                                            | Recovery point            |
| -------------------------------------- | --------------------------------------------------------------------------------- | ------------------------- |
| **Nightly encrypted dump** (this repo) | Project loss, account loss, bad migration, logical corruption, malicious deletion | up to **24h** on its own  |
| **Hourly tail + replay**               | Everything above, with far less loss                                              | **~1h**                   |
| **Nightly file backup**                | Losing the files authors upload, or the project that stores them                  | up to **24h**             |
| **Supabase's own backups**             | Infrastructure failure                                                            | plan-dependent; see below |

**Point-in-time recovery is not enabled.** Supabase offers PITR as a paid add-on
(~$100/mo/project) giving roughly 2-minute granularity. Instead, the append-only
logs do the same job more cheaply: [tail.sh](supabase/dr/tail.sh) exports
`audit_log` and `token_events` every hour — a few kilobytes, since they are the
only tables that change in a way a restore needs — and
[replay.sql](supabase/dr/replay.sql) applies them over a restored dump. That is
the whole reason the ledger exists, and it brings the recovery point from 24
hours to about one.

Demonstrated rather than assumed: restoring a nightly dump alone loses the
changes made after it, and replaying the tail brings them back to exactly the
state before the failure.

**Check what your Supabase plan actually provides**, because it is currently an
unexamined assumption:

- **Free** — no meaningful recoverable backup. Everything below is your _only_
  recovery.
- **Pro** — daily physical backups, 7-day retention, restored through Supabase
  support. Not drillable on demand.
- **PITR add-on** — the only thing that answers "bad migration at 14:03, noticed
  at 14:20" without losing the rest of the day.

Supabase's backups and this repo's backups are not redundant with each other.
Theirs restore faster; ours are the ones that survive losing the account, can be
rehearsed whenever you like, and are the only copy you hold the keys to.

---

## What a backup contains

`supabase/dr/dump.sh` writes six artifacts, each encrypted separately:

| Artifact                                                                                             | Why                                                                                                                                                                                                                   |
| ---------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `public.dump`                                                                                        | Application schema **and** data, custom format (so a restore can be surgical: `pg_restore -t submissions`)                                                                                                            |
| `auth.dump`                                                                                          | `auth.users` + `auth.identities`, data only                                                                                                                                                                           |
| `roles.sql`                                                                                          | Cluster roles via `pg_dumpall --globals-only --no-role-passwords`                                                                                                                                                     |
| `extensions.sql`                                                                                     | `create extension` DDL. **Not carried by `pg_dump`** — extensions are cluster state, not schema state                                                                                                                 |
| _(privileges)_                                                                                       | Carried inside `public.dump`. `--no-privileges` is deliberately **not** used — see below                                                                                                                              |
| `cron.json`                                                                                          | The `cron.job` table                                                                                                                                                                                                  |
| _(hourly)_ `token_events.csv`, `audit_log.csv`, `auth_users.csv`, `auth_identities.csv`, `tail.json` | Written by [tail.sh](supabase/dr/tail.sh) every hour to `<target>/tail/<date>/<time>Z/`, and applied by [replay.sh](supabase/dr/replay.sh). `emails` is deliberately absent: re-inserting its rows would re-send them |
| `manifest.json`                                                                                      | Row counts, watermarks, migration list, extensions, realtime table list, RLS policy count, vault secret _names_, and a SHA-256 of every other artifact                                                                |
| _(vault secret names live in the manifest)_                                                          | So a restore knows which secrets must be re-entered by hand                                                                                                                                                           |

Three of these exist because of things that are easy to get wrong:

- **`auth.dump` is not optional.** `public.scholars.id` references
  `auth.users(id) ON DELETE CASCADE`. A `public`-only dump restores into a
  project with zero scholars and dangling everything else. This is why the script
  uses `pg_dump` rather than `supabase db dump`, which is scoped to the schemas
  it knows about.
- **`cron.json` is captured separately** because `cron.job` lives outside every
  schema dump. That is exactly how the `remind-daily` job was silently lost once
  before — see `supabase/migrations/20260517230819_restore_remind_cron.sql`.
- **`extensions.sql` exists because a rehearsal lost `pg_net`.** It was created
  without a schema override, so on that project it lived in `public` and
  `drop schema public cascade` took it; nothing in the dump brought it back.
  `send_email()` then called a `net.http_post` that no longer existed — the row
  recorded, delivery best-effort, **not one email leaving**. That is the same
  failure mode migration `20260720020000` was written to fix, found again from the
  other direction. `drill.sh` now applies this file and asserts every recorded
  extension.
- **Vault _values_ are deliberately never captured.** They are set by hand on
  hosted projects and belong in a password manager, not in an artifact CI can
  write. The manifest records the _names_ so a restore knows what is missing.

### The files authors upload

The dump holds a row for each file, not the file, and Supabase's own database
backups don't hold the files either. [backup-files.sh](supabase/dr/backup-files.sh)
copies them at the end of the nightly backup.

- **What it does.** It downloads each file it doesn't already hold, checks it
  against the SHA-256 taken when it was uploaded, encrypts it, and stores it at
  `<target>/files/<YYYY-MM>/<id>.age`. It then lists the bucket again and fails if
  any file has no copy.
- **Monthly sets.** Bucket rules lock each copy for 90 days and then delete it. Each
  new month begins by copying every file that still exists into its own set, inside
  the bucket. A file deleted from the site is no longer carried forward, so its last
  copy is gone within 90 days.
- **Why 90.** The oldest weekly dump is 56 days old, and a file's last copy can be a
  month older than its deletion. A `monthly/` dump older than that can still be
  restored, but only files that still exist come back with it.
- **What is lost.** Files uploaded since the last nightly run. The hourly tail does
  not cover them, because file names can identify authors and so stay out of the
  change log.

The hourly tail carries `deleted_files.csv`, the whole record of deleted files. It is
what stops a restore from bringing them back; see step 10.

### The manifest is what makes a drill an assertion

Without it, "the restore finished" is a feeling. With it, you can check exact row
counts per table, `auth.users` against `scholars`, the applied migration list,
the RLS policy count, and the realtime publication membership. A restore that
doesn't match the manifest is a failed restore, and you find out during the
drill instead of during the incident.

---

## Provisioning

**Step-by-step instructions are in
[supabase/dr/PROVISIONING.md](supabase/dr/PROVISIONING.md)** — follow that to set
this up, or to rebuild it if the storage account is ever lost. What follows is
the summary of what exists and why.

Four things to set up once. Until all four exist, the nightly job fails on its
first step with a message naming what's missing.

### 1. The age keypair

Backups are encrypted with [age](https://github.com/FiloSottile/age) in
**public-key mode**, which buys one specific property: **CI can write backups but
cannot read any backup, including the one it just made.** A compromised
`GITHUB_TOKEN` or a malicious workflow gets you nothing.

On a trusted machine — **never in CI**, since the private half existing there
would defeat the entire arrangement:

```sh
age-keygen -pq=false -o backup-identity.txt   # the backup scripts refuse the newer, longer kind
grep 'public key' backup-identity.txt
```

- Commit **only** the public key to `supabase/dr/backup-recipient.age.pub`.
- Put `backup-identity.txt` in a password manager **and** somewhere offline.

> **If you lose the private key, every backup you hold becomes permanently
> unreadable.** There is no recovery path. Store it in two places before you
> enable the nightly job.

### 2. The bucket

Cloudflare R2 is the assumed target: S3-compatible, and free egress matters
because drills pull whole dumps.

1. Create a bucket, e.g. `reciprocal-backups`.
2. Add lifecycle rules for the grandfather-father-son tiers the workflow writes:
   `daily/` expire after 14 days, `weekly/` after 8 weeks, `monthly/` after 24
   months.
3. **Add prefix-scoped bucket lock rules** — 14 days on `production/daily/`, 56
   days on `production/weekly/`. This is what survives a compromised CI
   credential or a malicious insider; without it the backup credential is a
   single point of failure _for the backups themselves_. R2's feature is _bucket
   locks_, not S3 Object Lock: prefix-scoped, added after bucket creation, and
   they **override lifecycle rules**, so each lock is set equal to its tier's
   lifecycle rather than longer. `files/` has a lock and a lifecycle rule of 90 days
   each. Never use the indefinite option — it cannot be
   undone.
4. Create an API token scoped to **this bucket only**, with the narrowest
   permission R2 offers that can upload: _Object Read & Write_. R2 has no
   write-only object permission, so the CI credential can technically download
   ciphertext — which is exactly why confidentiality rests on age rather than on
   token scoping. **The credential cannot decrypt anything, and the bucket lock
   rules are what stop it deleting anything.** Do not use an Admin token; the nightly job
   never needs to manage buckets.

### 3. The database URL

**This is the step that will bite you.** Supabase's _direct_ database connection
is IPv6-only and GitHub-hosted runners are IPv4-only, so the obvious connection
string times out.

Use the **session-mode pooler**:

```
postgresql://postgres.<project-ref>:<password>@aws-0-<region>.pooler.supabase.com:5432/postgres
```

Port **5432**, not 6543 — the transaction-mode pooler does not support `pg_dump`.

### 4. Repository secrets

| Secret                        | Value                                                    |
| ----------------------------- | -------------------------------------------------------- |
| `PRODUCTION_DB_URL`           | Session pooler URI for production                        |
| `STAGING_DB_URL`              | Same for staging (lets you rehearse against a throwaway) |
| `BACKUP_S3_ENDPOINT`          | `https://<account-id>.r2.cloudflarestorage.com`          |
| `BACKUP_S3_BUCKET`            | Bucket name                                              |
| `BACKUP_S3_ACCESS_KEY_ID`     | Write-only token                                         |
| `BACKUP_S3_SECRET_ACCESS_KEY` | Write-only token                                         |

The file backup needs four more, a storage access key for each project:
`PRODUCTION_STORAGE_ACCESS_KEY_ID`, `PRODUCTION_STORAGE_SECRET_ACCESS_KEY`,
`STAGING_STORAGE_ACCESS_KEY_ID` and `STAGING_STORAGE_SECRET_ACCESS_KEY`. Until a
project has files, a missing key is only a warning; after that, the nightly job fails.
A key that is set but does not work fails it either way.

---

## Running a backup

Nightly at **08:00 UTC** — after the 22:00 UTC reminder cron, and outside likely
deploy hours. Objects land at `<target>/daily/<timestamp>/`, with copies
promoted to `weekly/` on Sundays and `monthly/` on the 1st.

On demand: **Actions → Backup → Run workflow**, choosing `production` or
`staging`. Do this against staging first — it exercises every step without
touching production.

Locally, against a running local stack:

```sh
DB_URL="postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
PGSSLMODE=disable \
OUT_DIR=/tmp/dr-out \
AGE_RECIPIENT="$(grep -oE 'age1[0-9a-z]+' supabase/dr/backup-recipient.age.pub)" \
./supabase/dr/dump.sh
```

Omitting `AGE_RECIPIENT` leaves the output **unencrypted** and prints a loud
warning. That's fine for a local drill and must never be uploaded.

The script has three safety behaviors worth knowing:

- It **refuses to write into an existing `OUT_DIR`**, so a half-populated
  directory from a failed run is never uploaded as though it were complete.
- If it fails before encryption finishes, it **deletes the whole output
  directory**, so plaintext copies of everyone's data are never left behind. The
  CI action independently re-checks that nothing unencrypted is about to be
  uploaded.
- It **pulls its container images with up to five retries and backoff, trying
  ECR Public, Google's Docker Hub mirror (`mirror.gcr.io`), and Docker Hub in
  turn**, because every registry throttles anonymous pulls per IP and GitHub
  runners share IPs. An image already present locally is used without touching
  any registry. In CI, the `dr-images` action loads both images from the Actions
  cache first, so a registry is normally contacted only about once a week.

### Verifying a backup by hand

The full procedure — including the tools you need, why it must be run outside the
repository, and cleaning up the decrypted copy afterward — is
**[PROVISIONING.md § 5c](supabase/dr/PROVISIONING.md#5c-prove-you-can-read-it-back)**.
It is kept in one place on purpose: a verification procedure that exists in two
places drifts, and the copy you follow during an incident will be the stale one.

In short: download the prefix, `age -d` each artifact, check every file against
the `sha256` map inside `manifest.json`, and confirm `auth_user_count` equals the
`scholars` row count. Do it at least once per quarter — an untested backup is a
hypothesis.

## Restoring

Every restore follows the same shape. Deviating from it is how a recovery turns
into a second incident.

### The procedure

> **You do not need Postgres installed.** [supabase/dr/psql.sh](supabase/dr/psql.sh)
> runs psql through a container and takes any argument psql does — `-c`, `-f`
> (paths resolve from the repository root), or nothing for an interactive shell.
> `dump.sh` and `drill.sh` already work this way; this exposes it for the manual
> steps, so a recovery never stalls on `psql: command not found`.
>
> ```sh
> DB_URL="postgresql://postgres.<ref>:<pw>@aws-0-<region>.pooler.supabase.com:5432/postgres" \
>   ./supabase/dr/psql.sh -c "select 1"
> ```
>
> The Supabase dashboard's SQL editor is **not** a substitute for the scripts:
> `quarantine.sql` and `rearm.sql` use psql meta-commands (`\echo`,
> `\set ON_ERROR_STOP`) that it cannot run.

**0. Decide the target.** Restoring _over_ a live database is almost never right.
Restore into a fresh project, or into a scratch schema, and move the rows you
need. The one exception is a total loss, where there is nothing to protect.

**1. Fetch and verify before touching anything.** Check the artifacts against the
manifest's own SHA-256 map, then read the manifest: `db.migrations` tells you
which schema this data belongs to. Restoring a dump into a tree at a different
migration state is a mismatch worth catching now.

**2. Quarantine — BEFORE you destroy anything.**

```sh
DB_URL=... ./supabase/dr/psql.sh -f supabase/dr/quarantine.sql
```

Order matters more than it looks. `quarantine.sql` records the realtime
publication's membership, and **the dump does not carry it** — publications are
database-level objects, so `pg_dump --schema=public` emits nothing for them. Drop
`public` first and the publication empties, quarantine records zero tables, and
you finish with a restore where every row and every policy is present and
realtime is silently dead on all 14 tables. The app loads and simply stops
updating.

Its record lives in a `dr` schema, not `public`, so it survives the drop. Re-runs
keep the first capture rather than overwriting it, for the same reason.

**3. Apply the schema** — `supabase db push`, or `pg_restore --section=pre-data`.

**4. Quarantine (again, harmless).**

```sh
DB_URL=... ./supabase/dr/psql.sh -f supabase/dr/quarantine.sql
```

Disables the email trigger, unschedules cron, drops the realtime publication, and
records exactly what it changed so step 7 can reverse it.

**5. Load the data.**

```sh
# Portable shape: pg_restore writes SQL to stdout, psql applies it in one session.
{ echo "set session_replication_role = replica;"
  pg_restore --data-only --no-owner --no-privileges -f - public.dump
} | DB_URL=... ./supabase/dr/psql.sh -v ON_ERROR_STOP=1 --single-transaction
```

Load `auth.dump` the same way. A `public`-only restore is not restorable:
`scholars.id` references `auth.users(id) ON DELETE CASCADE`, so without it every
scholar orphans.

Two notes on the `set session_replication_role = replica`:

- It suppresses every user trigger for the session — verified directly against
  this schema. It is cheap insurance rather than a strict requirement here: in a
  full `pg_restore`, triggers live in the post-data section and are created
  _after_ the data lands, so they do not fire on restored rows. Tested both with
  and without, restoring into a schema that already had all 16 audit triggers:
  neither produced a single manufactured row.
- Prefer it over `pg_restore --disable-triggers`, which emits
  `ALTER TABLE … DISABLE TRIGGER ALL` and needs more than table ownership — it
  may well fail against hosted Supabase. **Confirm which of the two your role can
  actually do during a drill, not during an incident.**

**6. Replay forward, if you have a tail.**

```sh
TAIL_DIR=/tmp/tail \
FROM_SEQ=<db.watermarks.audit_log from the restored manifest> \
TARGET_DB_URL=... ./supabase/dr/replay.sh
```

This loads the tail's rows and applies every `audit_log` entry past the
watermark, in `seq` order — which respects foreign-key causality for free,
because the original writes did.

> **Replay before anything else writes, including before re-arming.** `seq` is an
> identity column, so after a restore it resumes from the restored maximum and any
> write in between takes the very numbers the tail is carrying. `rearm.sql` stamps
> every scholar's reminder timestamp, which is enough to collide — that is exactly
> what happened the first time this was tested, and the replay reported success
> having quietly applied the wrong rows. `replay.sh` now refuses to run if
> `audit_log` has moved past the watermark, and says so.

**Here the trigger suppression is not optional.** Replay issues ordinary
`INSERT`/`UPDATE` statements against a schema whose triggers are live, so without
`session_replication_role = replica` every replayed row manufactures a fresh
`audit_log` and `token_events` entry dated today — fabricating a history in which
the whole economy moved at the moment of the restore. It is also what stops the
transaction immutability trigger from rejecting perfectly good historical rows.

**7. Verify before re-arming.** Every table count and `auth_user_count` against
the manifest, `npm run test:rls` to prove policies and grants survived, and
`tokens_as_of()` against `tokens` to prove the ledger agrees with state.

**8. Re-arm.**

```sh
DB_URL=... ./supabase/dr/psql.sh -f supabase/dr/rearm.sql
```

Rebuilds the publication from what quarantine recorded, reschedules cron,
re-enables mail last, and stamps the reminder timestamps to suppress one cycle —
see below. It then prints what only a human can do: re-enter the vault secrets,
deploy the edge functions, and repoint the app.

**9. Re-apply erasures.** Any scholar who exercised their right to be forgotten
is alive again in restored data. **This step is mandatory.** A backup taken before
someone asked to be forgotten still contains them, so a restore quietly recreates
data the platform said it had destroyed — a broken promise caused by the recovery
itself, and one nobody would notice.

```sh
DB_URL=... ./supabase/dr/psql.sh -f supabase/dr/reapply-erasures.sql
```

`public.erasures` exists precisely so that list survives the restore. It has no
foreign key to `scholars`, so it stays valid even against a restore predating the
accounts it names, and re-running it is harmless: `forget_scholar` only ever
removes.

For the same reason, repair the shortfall mints again. A backup predating
[20260902010000](supabase/migrations/20260902010000_backfill_shortfall_mints.sql)
brings back a ledger in which tokens were minted into venue reserves with no
transaction crediting them, and restoring does **not** re-run the migration:

```sh
DB_URL=... ./supabase/dr/psql.sh -c "select public._backfill_shortfall_mints();"
DB_URL=... ./supabase/dr/psql.sh -c "select * from public.conservation_violations();"
```

Both are idempotent and both read as assertions: the first returns 0 when there
was nothing to repair, and the second returns no rows when the restored economy
adds up. The manifest already checks that the row counts came back; this checks
that they still _mean_ something.

**10. Restore the files.** Last, so that files belonging to erased accounts are
already gone from the list. Decrypt `deleted_files.csv.age` from the **newest** tail
first. The dump still lists every file deleted after it was taken, so without that
record this step would bring them back.

```sh
DB_URL=<the restored project> TARGET=production \
DELETED_FILES=/tmp/tail/deleted_files.csv \
AGE_IDENTITY=/tmp/backup-identity.txt \
STORAGE_ACCESS_KEY_ID=... STORAGE_SECRET_ACCESS_KEY=... \
BACKUP_S3_ENDPOINT=... BACKUP_S3_BUCKET=... \
BACKUP_S3_ACCESS_KEY_ID=... BACKUP_S3_SECRET_ACCESS_KEY=... \
./supabase/dr/restore-files.sh
```

The storage key is one made on the **restored** project
([PROVISIONING.md § 6a](supabase/dr/PROVISIONING.md#6a-storage-access-keys)). The
script reads each file back out of storage and compares it with its fingerprint, and
names any file that has no backup. It is safe to run again.

### Why reminders get suppressed

Reminder de-duplication is stamped in the data — `scholars.status_reminder_time`
and `venues.transaction_reminder_time`. Restoring to a point before those stamps
re-arms reminders that already went out, so the next cycle mails real people a
second time. `rearm.sql` stamps everything to now, costing at most one skipped
cycle. The asymmetry is the argument: a skipped reminder is a minor annoyance,
duplicate mail to every scholar is not.

### Scenarios

| #   | Situation                               | Approach                                                                                                                                                                                |
| --- | --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | Total project or account loss           | The full procedure into a fresh project. This is the only case where "restore everything" is the right answer.                                                                          |
| 2   | Bad migration                           | Restore the pre-migration snapshot, then replay `audit_log` past the watermark the deploy recorded. Revert the migration in the repo before redeploying, or the next deploy repeats it. |
| 3   | Malicious or erroneous privileged actor | The Object-Locked daily copy is the one a stolen credential cannot have deleted. Restore it to a **scratch** project, diff against live, and re-insert only what is missing.            |
| 4   | One venue, one submission, one row      | `pg_restore --data-only -t <table>` into a `restore` schema, then `insert … select` the specific rows. Never restore over a live table.                                                 |
| 5   | Accidental cascade delete of a scholar  | Re-create the `auth.users` row with the same uuid; the FKs and `on_auth_user_created` re-link. `token_events` is FK-free by design, so the token history was never lost.                |
| 6   | Balances look wrong after a deploy      | **No restore.** Diff `tokens` against `tokens_as_of('<before the deploy>')` and repair only the difference. This keeps every legitimate transaction that happened since.                |
| 7   | A scholar's data must stay deleted      | `public.erasures`, re-applied at step 9 of every restore.                                                                                                                               |
| 8   | A `ReconciliationFailed` email arrives  | **No restore.** Read the newest `public.reconciliations` row, which names which checks failed and for whom, then follow the runbook below.                                              |

Scenario 6 is the common one in practice, and the only one that costs nothing:
it is a query and a targeted update, not a recovery.

### Responding to a ReconciliationFailed email

The email is a **summary**; `public.reconciliations` is the evidence. The mail
names only which checks were non-zero and by how many holders — never which
holders, and never by how much.

**Two emails in one day is usually one incident.** The nightly bounded run (22:15
UTC) and the weekly unbounded one (03:45 Sunday) compute conservation
identically, because `_since` bounds checks 2, 3 and 5 and never check 6. Two
mails naming the same count are the same violation seen twice, not an escalation.

**Do not run `reconcile_ledger()` to look.** It appends a `reconciliations` row
and mails the stewards again. Read the last run instead:

```sh
DB_URL=... ./supabase/dr/psql.sh -c "
select r.ran_at, r.result ->> 'window' as window,
       v ->> 'kind' as kind, v ->> 'holder' as holder, v ->> 'currency' as currency,
       (v ->> 'expected')::bigint as expected, (v ->> 'actual')::bigint as actual
from public.reconciliations r
cross join lateral jsonb_array_elements(r.result -> 'invariants' -> 'conservation_violations') v
where jsonb_typeof(r.result -> 'invariants' -> 'conservation_violations') = 'array'
order by r.ran_at desc limit 10;"
```

The `jsonb_typeof` guard is load-bearing: `conservation_violations` is a _string_
when the check was skipped, and `jsonb_array_elements` on a string errors.

Then, by check:

| Reported                   | First move                                                                                                                                        |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `conservation violations`  | `select * from public.conservation_violations();` — reads without writing a row or sending mail. Names every drifted holder, currency and amount. |
| `unattributed moves`       | The `tokens_as_of()` diff in scenario 6. Something moved value without a transaction.                                                             |
| `replay mismatches`        | Same diff. Either a write escaped the logging trigger, or the log was altered.                                                                    |
| `accounts with no scholar` | `ensure_scholar` repairs on the person's next load; check the `on_auth_user_created` trigger still exists.                                        |

Only once the repair is done, run `select public.reconcile_ledger();` **once,
deliberately**, to confirm the alarm clears — and check no new
`ReconciliationFailed` row appeared in `public.emails`.

## Drills

[supabase/dr/drill.sh](supabase/dr/drill.sh) restores a backup into a throwaway
database and **asserts the result against the manifest** — every table's row
count, `auth.users` against `scholars`, the append-only watermarks, the RLS
policy count, and whether `tokens_as_of()` still agrees with `tokens`. "The
restore finished" is a feeling; these are facts.

```sh
BACKUP_DIR=/tmp/backup \
TARGET_DB_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres \
AGE_IDENTITY=/tmp/backup-identity.txt \
./supabase/dr/drill.sh
```

[.github/workflows/backup-drill.yml](.github/workflows/backup-drill.yml) runs it
monthly at 09:00 UTC on the 1st against the newest real backup in object storage,
into a fresh Supabase stack on the runner, and finishes with `npm run test:rls` —
because row counts prove the data came back, and only the policy tests prove the
_security_ came back.

It also restores up to 20 files, chosen at random, into the runner's own storage with
[restore-files.sh](supabase/dr/restore-files.sh), and fails if any file has no backup.
[test-files.sh](supabase/dr/test-files.sh) runs the whole cycle against a local stack,
and CI runs it on every pull request.

### Measured restore time

| Date       | Target                | Time    | Notes                             |
| ---------- | --------------------- | ------- | --------------------------------- |
| 2026-08-04 | local stack           | 8s      | first drill                       |
| 2026-08-08 | **hosted production** | **33s** | first hosted rehearsal; 1 scholar |
| 2026-09-02 | **hosted production** | **23s** | first fully automated CI drill    |
| 2026-10-01 | **hosted production** | **21s** | restore lost `scholars_id_fkey`   |
| 2026-11-01 | **hosted production** | **15s** | RLS suite read ambient emails     |

Update after each run.

Read it narrowly. It covers decrypt, checksum verification, quarantine, and the
restore of schema, data, and auth into an already-provisioned stack. It does
**not** include provisioning a Supabase project, applying migrations, re-entering
vault secrets, deploying edge functions, or repointing the app — which is most of
the wall-clock time in scenario 1. It is also measured against a near-empty
database; it will grow with the data.

### What the drills found

Every finding below was invisible to every test in the repository, and each
would have produced a restore that looked completely successful.

**A bare Postgres database is not a valid restore target.** Restoring into one
completed successfully, matched every single row count, and silently produced a
database with **29 of 71 RLS policies missing** — because every policy calls
`auth.uid()` and the `auth` schema did not exist. Row counts alone would have
called that restore a success.

`drill.sh` now refuses such a target up front rather than reporting a puzzling
policy-count mismatch later. The practical consequence: drill into a provisioned
Supabase project or a local `supabase start` stack, never a plain database.

**The realtime publication and the extensions are not in the dump.** Both are
database-level objects, so `pg_dump --schema=public` emits nothing for either. A
restore brings back every row and every policy while leaving realtime dead on all
14 tables and `pg_net` absent — the app loads, stops updating live, and silently
sends no mail. `quarantine.sql` captures the publication (into a `dr` schema, so
it survives `drop schema public cascade`), `dump.sh` captures the extensions, and
`drill.sh` asserts both. **Quarantine must run before anything is dropped**, or it
records an empty publication.

**Grants are not policies, and losing them is invisible.** The dump was taken
with `--no-privileges`, which strips every `GRANT`. A rehearsal restore therefore
produced production with all 71 RLS policies, every row, correct watermarks, an
intact ledger — and **no table privileges for `anon` or `authenticated`**.
PostgREST connects as exactly those roles, so the database was complete and served
nothing; the app rendered "Unable to load" on every page. Every assertion in the
drill passed, because none of them looked at privileges.

`dump.sh` no longer passes `--no-privileges` (nor does the restore), the manifest
records a `grant_fingerprint` covering table _and_ column grants — the column ones
carry the INSERT/UPDATE allowlists that `20260802010000` relies on — and
`drill.sh` asserts it, plus a direct `has_table_privilege('anon', …)` check.

**A trigger we own on a table we don't is in no dump.** `on_auth_user_created`
sits on `auth.users` and runs `public.handle_new_scholar()`, so neither dump
carried it: `--schema=public` emits no triggers on tables in other schemas, and
`auth.dump` is `--data-only`. A restore brought back every row, policy, grant and
watermark — the drill passed outright — and still produced a database where
**every account created afterward gets no `scholars` row**, which is the orphan
account `20260901010000` exists to detect. `20260901000000` had already named the
risk in a comment: the trigger lives outside the schema set CI's drift guard
compares, so nothing had ever checked it was still there.

`dump.sh` captures triggers whose function lives in `public`/`private`, on
whatever schema they sit, and `drill.sh` restores them after the public and auth
restores. Found by the first drill that got far enough to run the RLS suite
against a restore, where it failed all 41 files on one missing fixture.

**Restore order decides which foreign keys exist.** `drill.sh` restored
`public.dump` in full, then `auth.dump`. A full restore adds foreign keys in its
post-data section and _validates_ each one against the rows present at that
moment — and at that moment `auth.users` was empty, so `scholars_id_fkey` failed
validation and was simply not created. The error went to `/dev/null`, every row
count matched, the drill printed `PASSED`, and the result was a database where
**deleting an account cascaded to nothing**. The incident procedure above is not
affected: it applies the schema first and loads data with `--data-only`.

`drill.sh` now restores auth data before `public`, prints (deduplicated) restore
errors instead of discarding them, and asserts `scholars_id_fkey` by name plus an
`fk_fingerprint` the manifest now records. Found by the 2026-10-01 drill, the
first to run `orcid_profiles_rls.sql`, whose last assertion deletes an auth user
and expects the cascade.

**The RLS suite assumed an empty database.** The 2026-11-01 restore passed every
assertion in `drill.sh`. Then `notification_correctness.sql` failed, because it
counted _every_ `EmailChanged` row in `public.emails`, and production had sent its
first real one since the previous drill. The backup was fine and the test was
wrong: the suite is written against fixtures, but the drill runs it against real
data. Tests now scope each read to their own fixtures, and `rls.yml` loads
`supabase/tests/_helpers/ambient_emails.psql` (one old row per email event) first,
so the next unscoped read fails on its pull request instead of in a drill.

It happened again with files on 2026-12-27, in the first drill to restore any (on
staging: two files came back intact, one of 50 MB, and one deleted after the dump
stayed deleted). Three assertions counted every download instead of their own.
`rls.yml` now loads `ambient_files.psql` as well.

### The drill needs a private key — use a second recipient

The automated drill has to decrypt, so CI needs an identity. Giving it the offline
one would be wrong; giving it nothing means the drill never runs.

The answer is a **second recipient on the same artifacts**. `age` encrypts a file
once and wraps the key for each recipient, so adding one costs a few dozen bytes
rather than a second copy, and either key opens the file independently.

- Your **offline** key stays the primary and is never in CI.
- A **drill** key lives in CI as `BACKUP_AGE_IDENTITY`, and can be rotated on its
  own by removing its public key from `backup-recipient.age.pub`. Old backups stay
  readable with the offline key.

Both public keys go in `supabase/dr/backup-recipient.age.pub`, one per line; the
dump action passes every `age1…` it finds.

> **On the "CI can write but not read" property.** Handing CI a decryption key
> does weaken it — but less than it appears, because CI already holds
> `PRODUCTION_DB_URL`. Anyone who compromises Actions can dump the database
> directly, so withholding a key protects little that is not already reachable.
> What the encryption genuinely protects is the artifacts **at rest in R2**,
> against a leaked bucket credential or a storage-provider compromise, and that is
> unaffected by who holds a key. The earlier design here called for a separate
> short-retention `drill/` copy; a second recipient achieves the same isolation
> with none of the machinery.

### Quarterly, by hand

The automated drill cannot exercise everything: `roles.sql` against a real hosted
auth stack, extension availability, the vault, `pg_cron`, `pg_net`, edge function
deploys, or the Vercel repoint. Once a quarter, walk this document by hand into a
throwaway hosted project and record how long it took. Don't automate that one —
the value is a human finding the step that has gone stale.

## Accounts and owners

Everything above concerns recovering _data_. This section concerns recovering
_access_, which no backup helps with: an off-platform dump of the database is
useless if nobody can reach the Vercel project to deploy it, or the registrar to
point the domain at it.

> **Status, 2026-08-23.** Every account below has exactly one human who can reach
> it, and that human is Amy Ko. There is no second steward yet, recruitment is
> ongoing, so **there is currently no account in this list that survives its
> owner becoming unavailable.** This is a known, accepted, temporary risk, and it
> is the single largest gap in this document. It is recorded here rather than in
> anyone's memory because that is the whole point of writing it down.

| Account          | What it holds                               | Owner  | Second person |
| ---------------- | ------------------------------------------- | ------ | ------------- |
| Squarespace      | The `reciprocal.reviews` domain and all DNS | Amy Ko | **none**      |
| Google Workspace | `stewards@` shared inbox, Drive             | Amy Ko | **none**      |
| Resend           | Outbound application email                  | Amy Ko | **none**      |
| Substack         | The newsletter and its subscriber list      | Amy Ko | **none**      |
| Supabase         | Production and staging databases            | Amy Ko | **none**      |
| Vercel           | Hosting and deployment                      | Amy Ko | **none**      |
| GitHub org       | Source, issues, discussions, CI secrets     | Amy Ko | **none**      |

### Why this matters more than it looks

The domain is the keystone. It is what `stewards@` resolves through, what Resend
signs mail as, and what the deployed application answers on. Losing access to
Squarespace does not merely take the website down: it silently disables the front
door, because mail to `stewards@reciprocal.reviews` stops resolving and senders
get a bounce rather than a person.

This is also not hypothetical for this project. The Slack workspace that preceded
the current support model was administered by one person who became unreachable,
and it could not be recovered. That is why the support model was rebuilt around
accounts on a domain the project controls. Reproducing that failure mode on the
domain itself would be worse in every respect.

### What to do while there is only one steward

These are mitigations, not fixes. The fix is a second person.

- **Recovery contacts.** Point each account's recovery email and phone at
  something a trusted second party can reach, so an account is recoverable even
  when its owner is not.
- **Credentials in a shared password manager**, with an emergency-access or
  inheritance contact configured. Most managers support a time-delayed release
  to a nominated person.
- **Google Workspace specifically.** A genuine second super admin requires a
  second licensed seat, so it cannot be arranged for free. Until then the
  Workspace super-admin account's recovery options are the only path back in, and
  they should be treated as such.
- **Revisit this table whenever a steward joins.** Adding a steward to the
  `scholars.steward` column grants them authority inside the application; it
  grants them nothing here. The two are entirely separate, and this table is the
  one that determines whether the project survives.

### On adding the second person

When a steward does join, the order that matters is: GitHub org owner and
Squarespace first, since source and domain are the two from which everything else
can be rebuilt, then Supabase and Vercel, then Workspace, Resend, and Substack.

## Related

- [ARCHITECTURE.md](ARCHITECTURE.md) — deployment pipeline and database management
- [supabase/dr/dump.sh](supabase/dr/dump.sh) — the backup itself, commented at length
- [supabase/dr/manifest.sql](supabase/dr/manifest.sql) — what gets recorded and why
- [DESIGN.md](DESIGN.md) — the support model these accounts exist to serve
