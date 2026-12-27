#!/usr/bin/env bash
#
# Copy the files authors have uploaded into the backup bucket, encrypted.
#
#   DB_URL=postgresql://... TARGET=production AGE_RECIPIENT=age1... \
#   STORAGE_ACCESS_KEY_ID=... STORAGE_SECRET_ACCESS_KEY=... \
#   BACKUP_S3_ENDPOINT=... BACKUP_S3_BUCKET=... \
#   BACKUP_S3_ACCESS_KEY_ID=... BACKUP_S3_SECRET_ACCESS_KEY=... ./supabase/dr/backup-files.sh
#
# The database dump holds a row for each file, not the file. This holds the file.
#
# MONTHLY SETS. Copies go to <target>/files/<YYYY-MM>/<id>.age, and bucket rules
# lock and then delete each one 90 days after it was written. A file never changes
# once stored, so it is downloaded once, and carried into each new month's set by
# a copy inside the bucket. A file deleted from the site stops being carried, and
# its last copy goes within 90 days. Until then it covers a restore from any daily
# or weekly dump, the oldest of which is 56 days.
#
# This job deletes nothing and cannot overwrite a locked copy. A file it already
# holds is skipped, so running it again is harmless.

set -euo pipefail

DR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${DB_URL:?DB_URL is required (session-mode pooler URI on port 5432)}"
: "${TARGET:?TARGET is required: production or staging}"
: "${BACKUP_S3_ENDPOINT:?}" "${BACKUP_S3_BUCKET:?}" "${BACKUP_S3_ACCESS_KEY_ID:?}" "${BACKUP_S3_SECRET_ACCESS_KEY:?}"
AGE_RECIPIENT="${AGE_RECIPIENT:-}"
MONTH="${MONTH:-$(date -u +%Y-%m)}"
. "$DR_DIR/files-lib.sh"

WORK="$(mktemp -d)"
# Plaintext manuscripts pass through here.
trap 'age_stop; rm -rf "$WORK"' EXIT

warn() { echo "${GITHUB_ACTIONS:+::warning::}$*"; }
bad() { echo "${GITHUB_ACTIONS:+::error::}$*" >&2; failed=$((failed + 1)); }
failed=0

pull_image "$PG_IMAGE"
echo "==> Backing up $TARGET's files into $MONTH"

# Try the key every night, files or not, so that a bad one is found before any file
# depends on it. Listing buckets needs only a working key, not the bucket itself.
buckets=""
if [ -n "${STORAGE_ACCESS_KEY_ID:-}" ] && [ -n "${STORAGE_SECRET_ACCESS_KEY:-}" ]; then
	resolve_storage
	if ! buckets="$(storage s3api list-buckets --query 'Buckets[].[Name]' --output text)"; then
		bad "$TARGET's storage key does not work. See supabase/dr/PROVISIONING.md, part 6."
		exit 1
	fi
	echo "  the storage key works"
fi

# This runs from `dev`, so it can be ahead of the project it backs up.
if [ "$(sql "select to_regclass('public.submission_files') is not null")" != "t" ]; then
	warn "$TARGET has no submission_files table yet, so there are no files to back up."
	exit 0
fi

READY="select id, sha256, size from public.submission_files where state = 'ready' order by id"
sql "$READY" >"$WORK/files"
total="$(wc -l <"$WORK/files" | tr -d ' ')"

if [ -z "${STORAGE_ACCESS_KEY_ID:-}" ] || [ -z "${STORAGE_SECRET_ACCESS_KEY:-}" ]; then
	if [ "$total" = 0 ]; then
		warn "No storage key for $TARGET, and no files yet. See supabase/dr/PROVISIONING.md, part 6."
		exit 0
	fi
	bad "$TARGET has $total files and no storage key, so NONE of them are backed up. See supabase/dr/PROVISIONING.md, part 6."
	exit 1
fi
if ! printf '%s\n' "$buckets" | grep -qx "$FILES_BUCKET"; then
	bad "$TARGET has no $FILES_BUCKET bucket, or its storage key cannot see it"
	exit 1
fi
if [ "$total" = 0 ]; then
	echo "  no files yet"
	exit 0
fi

AGE_ARGS=""
for _r in $(printf '%s' "$AGE_RECIPIENT" | tr ',' ' '); do
	printf '%s' "$_r" | grep -qE '^age1[02-9ac-hj-np-z]{58}$' || { echo "recipient '$_r' is not a well-formed age public key" >&2; exit 1; }
	AGE_ARGS="$AGE_ARGS -r $_r"
done
[ -n "$AGE_ARGS" ] || { echo "AGE_RECIPIENT is required: a manuscript is never uploaded unencrypted" >&2; exit 1; }

age_start
list_backups "$TARGET" >"$WORK/held"

kept=0 carried=0 added=0 gone=0
while IFS="$(printf '\t')" read -r id sha size <&3; do
	key="$TARGET/files/$MONTH/$id.age"
	if grep -q "^$MONTH $id " "$WORK/held"; then
		kept=$((kept + 1))
		continue
	fi
	from="$(grep " $id " "$WORK/held" | tail -1 | cut -d' ' -f1 || true)"
	if [ -n "$from" ]; then
		if backups s3 cp "s3://$BACKUP_S3_BUCKET/$TARGET/files/$from/$id.age" "s3://$BACKUP_S3_BUCKET/$key" --only-show-errors </dev/null; then
			carried=$((carried + 1))
			continue
		fi
		warn "could not carry $id over from $from; downloading it again"
	fi
	if ! storage s3 cp "s3://$FILES_BUCKET/$id" "$WORK/plain" --only-show-errors </dev/null; then
		# Deleted since the list was read is fine; anything else is a file we are losing.
		if [ "$(sql "select count(*) from public.submission_files where id = '$id'" </dev/null)" = 0 ]; then
			gone=$((gone + 1))
		else
			bad "$id could not be downloaded from storage"
		fi
		continue
	fi
	if [ "$(sha256_of "$WORK/plain")" != "$sha" ]; then
		bad "$id does not match the fingerprint taken when it was uploaded"
	elif age_run $AGE_ARGS -o "$WORK/sealed.age" "$WORK/plain" </dev/null &&
		backups s3 cp "$WORK/sealed.age" "s3://$BACKUP_S3_BUCKET/$key" --only-show-errors </dev/null; then
		added=$((added + 1))
	else
		bad "$id could not be encrypted and uploaded"
	fi
	rm -f "$WORK/plain" "$WORK/sealed.age"
done 3<"$WORK/files"

echo "  $total files: $kept already held, $carried carried into $MONTH, $added new, $gone deleted meanwhile"

# Ask again rather than trust the counts above: every file there is now must have a
# whole copy in this month's set. Encrypting only ever adds bytes.
list_backups "$TARGET" >"$WORK/held"
sql "$READY" >"$WORK/now"
while IFS="$(printf '\t')" read -r id _ size <&3; do
	# Uploaded since this run began: tomorrow's.
	grep -q "^$id" "$WORK/files" || continue
	held="$(grep "^$MONTH $id " "$WORK/held" | cut -d' ' -f3 || true)"
	if [ -z "$held" ]; then
		bad "$id has no backup"
	elif [ "$held" -le "$size" ]; then
		bad "$id has a truncated backup"
	fi
done 3<"$WORK/now"

if [ "$failed" != 0 ]; then
	echo "==> FAILED: $failed problems" >&2
	exit 1
fi
echo "==> Every file has a backup"
