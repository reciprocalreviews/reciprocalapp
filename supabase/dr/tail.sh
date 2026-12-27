#!/usr/bin/env bash
#
# Export the append-only logs written since a cutoff — the "tail" that closes the
# gap between nightly backups.
#
#   DB_URL=postgresql://... AGE_RECIPIENT=age1... ./supabase/dr/tail.sh
#
# WHY THIS IS SMALL ENOUGH TO RUN HOURLY
#
# A full dump every hour would be wasteful and slow. But the recovery gap is not
# about re-copying the whole database — it is about the changes since the last
# copy, and every one of those is already recorded in two append-only tables:
#
#   token_events  every change of token ownership
#   audit_log     every insert, update and delete across the 16 mutable tables,
#                 with the whole row on both sides
#
# Replaying those forward over last night's dump reconstructs the database, so an
# hourly export of a few kilobytes buys the same recovery point that an hourly
# full backup would.
#
# WHAT IS DELIBERATELY NOT HERE
#
#   `emails`  — append-only, but re-inserting its rows RE-SENDS them: the
#               send_on_email_insert trigger posts every row to the edge function.
#               A tail that mails your users on replay is worse than a lost hour
#               of send records.
#   `submission_files` — not in the change log, because a file's original name often
#               names its authors. Files uploaded since the dump are lost with it.
#   `tokens`, `transactions`, and the other mutable tables — reconstructed by
#               replaying token_events and audit_log, so copying them too would
#               be redundant and would reintroduce the ordering problem the logs
#               exist to solve.
#
# AUTH IS INCLUDED, because it has to be. A scholar who signed up in the last
# hour has a `scholars` row inside audit_log and an `auth.users` row nowhere —
# and scholars.id references auth.users(id), so replaying without it fails on the
# foreign key.
#
# DELETED FILES ARE INCLUDED, all of them and not only the window's. The dump lists
# every file deleted after it was taken, and backups keep copies for up to 90 days,
# so restore-files.sh needs this to keep a restore from bringing them back. It is a
# random id and some times per file, and says nothing about whose it was.
#
# THE WINDOW OVERLAPS ON PURPOSE. Scheduled GitHub workflows can run 20–30 minutes
# late under load, so an exactly-one-hour window would leave holes. Three hours at
# an hourly cadence means two consecutive misses are still covered, and replay
# deduplicates on `seq`.

set -euo pipefail

DR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${DB_URL:?DB_URL is required (session-mode pooler URI on port 5432)}"
OUT_DIR="${OUT_DIR:-dr-tail}"
PG_IMAGE="${PG_IMAGE:-public.ecr.aws/docker/library/postgres:17}"
ALPINE_IMAGE="${ALPINE_IMAGE:-public.ecr.aws/docker/library/alpine:3}"
AGE_RECIPIENT="${AGE_RECIPIENT:-}"
PGSSLMODE="${PGSSLMODE:-require}"
WINDOW_HOURS="${WINDOW_HOURS:-3}"

command -v docker >/dev/null || { echo "docker is required" >&2; exit 1; }
. "$DR_DIR/images.sh"

# Same preflight as dump.sh: a malformed recipient must fail now, not after the
# export has been written to disk in plaintext. See the longer note there.
for _r in $(printf '%s' "$AGE_RECIPIENT" | tr ',' ' '); do
	if ! printf '%s' "$_r" | grep -qE '^age1[02-9ac-hj-np-z]{58}$'; then
		echo "recipient '$_r' is not a well-formed age public key" >&2
		echo "(expected age1 + 58 bech32 chars; got ${#_r} chars total)" >&2
		exit 1
	fi
done

[ -e "$OUT_DIR" ] && { echo "OUT_DIR '$OUT_DIR' already exists; remove it first" >&2; exit 1; }
mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)"

ENCRYPTED=0
cleanup() {
	local code=$?
	if [ "$code" -ne 0 ] && [ "$ENCRYPTED" -eq 0 ]; then
		echo "!! failed before encryption completed — removing plaintext in $OUT_ABS" >&2
		rm -rf "$OUT_ABS"
	fi
}
trap cleanup EXIT

CONTAINER_URL="$(printf '%s' "$DB_URL" | sed -E 's#@(127\.0\.0\.1|localhost)([:/])#@host.docker.internal\2#')"

pgrun() {
	docker run --rm --user "$(id -u):$(id -g)" \
		--add-host=host.docker.internal:host-gateway \
		-v "$OUT_ABS:/out" -e PGURL="$CONTAINER_URL" -e PGSSLMODE="$PGSSLMODE" \
		-e PGCONNECT_TIMEOUT=15 -e W="$WINDOW_HOURS" \
		"$PG_IMAGE" bash -c "$1"
}
say() { printf '  %s\n' "$*"; }

echo "==> Tailing the last ${WINDOW_HOURS}h"
pull_image "$PG_IMAGE"

# The cutoff is built once, here, and interpolated as a literal. An earlier
# version passed WINDOW_HOURS into the container and referenced it inside the
# quoted SQL, where it was expanded by the OUTER shell instead — three layers of
# quoting hiding a plain bug. WINDOW_HOURS is our own integer, so interpolating
# it is safe as well as legible.
CUT="now() - interval '${WINDOW_HOURS} hours'"

# `at` is clock_timestamp() on both log tables — real wall-clock — so comparing it
# against now() from this separate transaction is sound. CSV with a header so a
# replay can \copy it straight back and a human can read it.
copy_out() { # copy_out <select> <file>
	pgrun "psql \"\$PGURL\" -X -q -c \"\\copy ($1) to /out/$2 (format csv, header)\""
}

copy_out "select * from public.token_events where at >= $CUT order by seq" token_events.csv
copy_out "select * from public.audit_log where at >= $CUT order by seq" audit_log.csv
copy_out "select * from auth.users where created_at >= $CUT" auth_users.csv
copy_out "select * from auth.identities where created_at >= $CUT" auth_identities.csv

# Guarded, because this workflow runs from `dev` and can be ahead of production.
if [ "$(pgrun "psql \"\$PGURL\" -X -tAc \"select to_regclass('public.deleted_files') is not null\"" | tr -d '[:space:]')" = "t" ]; then
	copy_out "select * from public.deleted_files order by deleted_at" deleted_files.csv
fi

# The watermarks a replay stops at, and the counts to check it against.
pgrun "psql \"\$PGURL\" -X -tAc \"
select jsonb_pretty(jsonb_build_object(
	'taken_at', to_char(now() at time zone 'utc', 'YYYY-MM-DD\\\"T\\\"HH24:MI:SS\\\"Z\\\"'),
	'window_hours', ${WINDOW_HOURS},
	'max_seq', jsonb_build_object(
		'token_events', (select coalesce(max(seq),0) from public.token_events),
		'audit_log', (select coalesce(max(seq),0) from public.audit_log),
		'transactions', (select coalesce(max(seq),0) from public.transactions)
	)
))\" > /out/tail.json"

for f in "$OUT_ABS"/*.csv; do
	printf '  %-22s %s rows\n' "$(basename "$f")" "$(( $(wc -l < "$f") - 1 ))"
done
say "watermarks: $(tr -d ' \n' < "$OUT_ABS/tail.json" | sed 's/.*"max_seq"://;s/}}$/}/')"

if [ -z "$AGE_RECIPIENT" ]; then
	echo "!! AGE_RECIPIENT unset — output is PLAINTEXT. Local drills only." >&2
	ENCRYPTED=1
else
	AGE_ARGS=""
	for _r in $(printf '%s' "$AGE_RECIPIENT" | tr ',' ' '); do AGE_ARGS="$AGE_ARGS -r $_r"; done
	if command -v age >/dev/null 2>&1; then
		for f in "$OUT_ABS"/*; do
			case "$f" in *.age) continue ;; esac
			age $AGE_ARGS -o "$f.age" "$f" && rm -f "$f"
		done
	else
		pull_image "$ALPINE_IMAGE"
		docker run --rm -v "$OUT_ABS:/out" -e AGE_ARGS="$AGE_ARGS" -e UIDGID="$(id -u):$(id -g)" "$ALPINE_IMAGE" sh -c '
			set -e; apk add --no-cache age >/dev/null
			for f in /out/*; do case "$f" in *.age) continue ;; esac; age $AGE_ARGS -o "$f.age" "$f"; rm -f "$f"; done
			chown -R "$UIDGID" /out'
	fi
	ENCRYPTED=1
	say "encrypted"
fi
