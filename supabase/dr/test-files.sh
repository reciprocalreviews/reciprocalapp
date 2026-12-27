#!/usr/bin/env bash
#
# Prove backup-files.sh and restore-files.sh work, against the LOCAL stack.
#
#   ./supabase/dr/test-files.sh
#
# A second private bucket stands in for the backup bucket. What it cannot show is
# anything about the real one: its lock and expiry rules, or a hosted project's
# storage keys. A run of the Backup and Backup drill workflows on staging does that.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# CI has the pinned CLI on its path and no node_modules, where npx would fetch another.
SUPABASE="$(command -v supabase || echo node_modules/.bin/supabase)"
eval "$("$SUPABASE" status -o env 2>/dev/null | grep -E '^(DB_URL|S3_PROTOCOL_[A-Z_]+|STORAGE_S3_URL)=')"
case "$DB_URL" in *@127.0.0.1:*) ;; *) echo "refusing: $DB_URL is not a local stack" >&2; exit 1 ;; esac
export DB_URL PGSSLMODE=disable TARGET=production
export STORAGE_ENDPOINT="$STORAGE_S3_URL" STORAGE_REGION="$S3_PROTOCOL_REGION"
export STORAGE_ACCESS_KEY_ID="$S3_PROTOCOL_ACCESS_KEY_ID" STORAGE_SECRET_ACCESS_KEY="$S3_PROTOCOL_ACCESS_KEY_SECRET"
export BACKUP_S3_ENDPOINT="$STORAGE_S3_URL" BACKUP_S3_REGION="$S3_PROTOCOL_REGION" BACKUP_S3_BUCKET=dr-test-backups
export BACKUP_S3_ACCESS_KEY_ID="$S3_PROTOCOL_ACCESS_KEY_ID" BACKUP_S3_SECRET_ACCESS_KEY="$S3_PROTOCOL_ACCESS_KEY_SECRET"

DR_DIR="$PWD/supabase/dr"
. "$DR_DIR/files-lib.sh"
WORK="$(mktemp -d)"
OUT="$WORK/out"
A=00000000-0000-4000-8000-0000000d0001
B=00000000-0000-4000-8000-0000000d0002
C=00000000-0000-4000-8000-0000000d0003
clean() {
	storage s3 rm "s3://$BACKUP_S3_BUCKET" --recursive --only-show-errors >/dev/null 2>&1 || true
	storage s3 rb "s3://$BACKUP_S3_BUCKET" >/dev/null 2>&1 || true
	for id in $A $B $C; do storage s3 rm "s3://$FILES_BUCKET/$id" --only-show-errors >/dev/null 2>&1 || true; done
	sql "delete from public.submission_files where id in ('$A','$B','$C');
		delete from public.deleted_files where id in ('$A','$B','$C')" </dev/null || true
	age_stop
	rm -rf "$WORK"
}
trap clean EXIT

n=0
ok() { n=$((n + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { printf '  \033[31m✗\033[0m %s\n' "$1"; [ ! -f "$OUT" ] || sed 's/^/      /' "$OUT"; exit 1; }
passes() { local what="$1"; shift; if "$@" >"$OUT" 2>&1; then ok "$what"; else no "$what"; fi; }
fails() { # fails <what> <message it must give> <command...>
	local what="$1" why="$2"; shift 2
	if "$@" >"$OUT" 2>&1; then no "$what (it passed)"; fi
	grep -q "$why" "$OUT" && ok "$what" || no "$what (for another reason)"
}
says() { grep -q "$2" "$OUT" && ok "$1" || no "$1"; }
stored() { storage s3api head-object --bucket "$FILES_BUCKET" --key "$1" >/dev/null 2>&1; }

pull_image "$PG_IMAGE"
age_start
# The classic kind, which is what the backup keys are and all the scripts accept.
if [ -z "$AGE_CONTAINER" ]; then age-keygen -pq=false -o "$WORK/identity" 2>/dev/null
else docker exec "$AGE_CONTAINER" age-keygen -pq=false -o "$WORK/identity" 2>/dev/null; docker exec "$AGE_CONTAINER" chown "$(id -u):$(id -g)" "$WORK/identity"; fi
export AGE_IDENTITY="$WORK/identity"
AGE_RECIPIENT="$(grep -oE 'age1[0-9a-z]+' "$WORK/identity")"
export AGE_RECIPIENT

[ "$(sql "select count(*) from public.submission_files where state = 'ready'" </dev/null)" = 0 ] ||
	{ echo "the local stack already has files; run npm run reset first" >&2; exit 1; }
storage s3 mb "s3://$BACKUP_S3_BUCKET" >/dev/null

add_file() { # add_file <id> <contents>
	printf '%%PDF-1.7 %s' "$2" >"$WORK/$1"
	storage s3 cp "$WORK/$1" "s3://$FILES_BUCKET/$1" --content-type application/pdf --only-show-errors
	# No draft or kind behind it: replica mode skips the foreign keys.
	sql "set session_replication_role = replica;
		insert into public.submission_files (id, draft, kind, original_name, size, format, state, sha256, ready_at)
		values ('$1', gen_random_uuid(), gen_random_uuid(), 'x.pdf', $(wc -c <"$WORK/$1" | tr -d ' '), 'pdf', 'ready', '$(sha256_of "$WORK/$1")', now())" </dev/null
}

echo "==> Backing up"
passes "nothing to do without files" ./supabase/dr/backup-files.sh
says "but the storage key is tried" "the storage key works"
fails "a storage key that does not work is reported" "storage key does not work" env STORAGE_SECRET_ACCESS_KEY=wrong ./supabase/dr/backup-files.sh
add_file $A "first file"
add_file $B "second file"
fails "files with no storage key are reported" "NONE of them are backed up" env STORAGE_ACCESS_KEY_ID= ./supabase/dr/backup-files.sh
passes "new files are copied" env MONTH=2026-01 ./supabase/dr/backup-files.sh
says "both of them" "2 new"
storage s3 cp "s3://$BACKUP_S3_BUCKET/production/files/2026-01/$A.age" "$WORK/sealed" --only-show-errors
head -c 21 "$WORK/sealed" | grep -q "age-encryption.org/v1" && ok "copies are encrypted" || no "copies are encrypted"
passes "a second run" env MONTH=2026-01 ./supabase/dr/backup-files.sh
says "copies nothing again" "2 already held, 0 carried into 2026-01, 0 new"

# Gone from storage but not the database, so only the bucket's own copy can carry it.
storage s3 rm "s3://$FILES_BUCKET/$A" --only-show-errors
passes "a new month" env MONTH=2026-02 ./supabase/dr/backup-files.sh
says "is filled without downloading" "2 carried into 2026-02, 0 new"

add_file $C "third file"
printf 'tampered' >"$WORK/bad"
storage s3 cp "$WORK/bad" "s3://$FILES_BUCKET/$C" --content-type application/pdf --only-show-errors
fails "a changed file is not backed up" "does not match the fingerprint" env MONTH=2026-02 ./supabase/dr/backup-files.sh
says "and is reported as missing" "$C has no backup"
storage s3 rm "s3://$FILES_BUCKET/$C" --only-show-errors
fails "a file missing from storage is reported" "could not be downloaded" env MONTH=2026-02 ./supabase/dr/backup-files.sh
sql "delete from public.submission_files where id = '$C'; delete from public.deleted_files where id = '$C'" </dev/null

echo "==> Restoring"
for format in $(sql "select unnest(enum_range(null::public.file_format))" </dev/null); do
	grep -q "when '$format' then" supabase/dr/restore-files.sh || no "every format has a type ($format has none)"
done
ok "every format has a type"
# As a disaster leaves it: empty storage, and a dump that still lists a file deleted since.
storage s3 rm "s3://$FILES_BUCKET/$B" --only-show-errors
echo "id,deleted_at,removable_at,removed_at
$B,2026-02-02 00:00:00+00,2026-02-02 00:00:00+00,2026-02-02 01:00:00+00" >"$WORK/deleted_files.csv"
fails "the deletion record is required" "DELETED_FILES is required" ./supabase/dr/restore-files.sh
passes "files are restored" env DELETED_FILES="$WORK/deleted_files.csv" ./supabase/dr/restore-files.sh
says "with matching fingerprints" "1 files restored, each matching"
storage s3 cp "s3://$FILES_BUCKET/$A" "$WORK/back" --only-show-errors
cmp -s "$WORK/back" "$WORK/$A" && ok "the file is the original" || no "the file is the original"
[ "$(storage s3api head-object --bucket "$FILES_BUCKET" --key "$A" --query ContentType --output text)" = application/pdf ] &&
	ok "with its type" || no "with its type"
stored "$B" && no "a file deleted since the dump stays deleted" || ok "a file deleted since the dump stays deleted"
[ "$(sql "select count(*) from public.submission_files where id = '$B'" </dev/null)" = 0 ] && ok "and is no longer listed" || no "and is no longer listed"
storage s3 rm "s3://$BACKUP_S3_BUCKET/production" --recursive --only-show-errors
fails "a file without a backup fails the restore" "$A has no backup" env DELETED_FILES=none SAMPLE=1 ./supabase/dr/restore-files.sh

echo "==> $n checks passed"
