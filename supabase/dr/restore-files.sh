#!/usr/bin/env bash
#
# Put a restored project's files back into its storage, and prove they are right.
# Run it AFTER the database is restored and erasures are re-applied.
#
#   DB_URL=postgresql://<the restored project> TARGET=production \
#   DELETED_FILES=/tmp/tail/deleted_files.csv AGE_IDENTITY=/tmp/backup-identity.txt \
#   STORAGE_ACCESS_KEY_ID=... STORAGE_SECRET_ACCESS_KEY=... \
#   BACKUP_S3_ENDPOINT=... BACKUP_S3_BUCKET=... \
#   BACKUP_S3_ACCESS_KEY_ID=... BACKUP_S3_SECRET_ACCESS_KEY=... ./supabase/dr/restore-files.sh
#
# DELETED_FILES is deleted_files.csv from the NEWEST hourly tail, decrypted. A dump
# still lists every file deleted after it was taken, and their copies outlive them
# by up to 90 days, so without this a restore brings back files the site said were
# gone. Set it to `none` only when no tail survives.
#
#   TARGET   whose backups to read: production or staging
#   SAMPLE   restore only this many files, chosen at random (the drill does this).
#            Every file is still checked for having a backup.

set -euo pipefail

DR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${DB_URL:?DB_URL is required: the RESTORED project}"
: "${TARGET:?TARGET is required: whose backups to read, production or staging}"
: "${DELETED_FILES:?DELETED_FILES is required: deleted_files.csv from the newest tail, or none}"
: "${AGE_IDENTITY:?AGE_IDENTITY is required: path to the age private key}"
: "${STORAGE_ACCESS_KEY_ID:?}" "${STORAGE_SECRET_ACCESS_KEY:?}"
: "${BACKUP_S3_ENDPOINT:?}" "${BACKUP_S3_BUCKET:?}" "${BACKUP_S3_ACCESS_KEY_ID:?}" "${BACKUP_S3_SECRET_ACCESS_KEY:?}"
SAMPLE="${SAMPLE:-}"
case "$SAMPLE" in *[!0-9]*) echo "SAMPLE must be a number" >&2; exit 1 ;; esac
. "$DR_DIR/files-lib.sh"

WORK="$(mktemp -d)"
trap 'age_stop; rm -rf "$WORK"' EXIT
bad() { echo "  ✗ $*" >&2; failed=$((failed + 1)); }
failed=0

pull_image "$PG_IMAGE"
if [ "$(sql "select to_regclass('public.submission_files') is not null")" != "t" ]; then
	echo "==> This backup predates files, so there are none to restore"
	exit 0
fi

echo "==> Applying deletions made since the dump"
if [ "$DELETED_FILES" = none ]; then
	echo "  !! no record given: files deleted after the dump WILL come back" >&2
else
	[ -f "$DELETED_FILES" ] || { echo "no file at $DELETED_FILES" >&2; exit 1; }
	# Through a table of its own, since the dump already has the older ones.
	sql "create schema if not exists dr; drop table if exists dr.deleted_files; create table dr.deleted_files (like public.deleted_files)"
	sql "\\copy dr.deleted_files from pstdin (format csv, header)" <"$DELETED_FILES"
	sql "insert into public.deleted_files select * from dr.deleted_files on conflict (id) do nothing; drop table dr.deleted_files"
fi
echo "  $(sql "with d as (delete from public.submission_files f using public.deleted_files x where x.id = f.id returning 1) select count(*) from d") files had been deleted and stay deleted"

[ "$(sql "select count(*) from storage.buckets where id = '$FILES_BUCKET' and not public")" = 1 ] || {
	echo "the private $FILES_BUCKET bucket is missing; apply the migrations to this project first" >&2
	exit 1
}

resolve_storage
cp "$AGE_IDENTITY" "$WORK/identity"
chmod 600 "$WORK/identity"
age_start
list_backups "$TARGET" >"$WORK/held"
sql "select id, sha256, case format
	when 'pdf' then 'application/pdf'
	when 'docx' then 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
	when 'odt' then 'application/vnd.oasis.opendocument.text'
	when 'xlsx' then 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
	when 'csv' then 'text/csv' when 'txt' then 'text/plain'
	when 'png' then 'image/png' when 'jpg' then 'image/jpeg' when 'zip' then 'application/zip' end
	from public.submission_files where state = 'ready' order by random()" >"$WORK/files"

echo "==> Restoring $(wc -l <"$WORK/files" | tr -d ' ') files${SAMPLE:+ (a sample of up to $SAMPLE)}"
restored=0
while IFS="$(printf '\t')" read -r id sha type <&3; do
	from="$(grep " $id " "$WORK/held" | tail -1 | cut -d' ' -f1 || true)"
	if [ -z "$from" ]; then
		bad "$id has no backup"
		continue
	fi
	if [ -z "$type" ]; then
		bad "$id is in a format this script has no type for; add it to the list above"
		continue
	fi
	if [ -n "$SAMPLE" ] && [ "$restored" -ge "$SAMPLE" ]; then continue; fi
	rm -f "$WORK/sealed.age" "$WORK/plain" "$WORK/back"
	# Fetched back out of storage and compared, so this proves what a reader would get.
	if backups s3 cp "s3://$BACKUP_S3_BUCKET/$TARGET/files/$from/$id.age" "$WORK/sealed.age" --only-show-errors </dev/null &&
		age_run -d -i "$WORK/identity" -o "$WORK/plain" "$WORK/sealed.age" </dev/null &&
		[ "$(sha256_of "$WORK/plain")" = "$sha" ] &&
		storage s3 cp "$WORK/plain" "s3://$FILES_BUCKET/$id" --content-type "$type" --only-show-errors </dev/null &&
		storage s3 cp "s3://$FILES_BUCKET/$id" "$WORK/back" --only-show-errors </dev/null &&
		[ "$(sha256_of "$WORK/back")" = "$sha" ]; then
		restored=$((restored + 1))
	else
		bad "$id was not restored intact"
	fi
done 3<"$WORK/files"

if [ "$failed" != 0 ]; then
	echo "==> FAILED: $restored restored, $failed problems" >&2
	exit 1
fi
echo "==> $restored files restored, each matching its fingerprint"
