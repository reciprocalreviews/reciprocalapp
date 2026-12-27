# Sourced by backup-files.sh and restore-files.sh, not executed.
#
# What both need: a way to ask the database, a way to reach the project's storage
# and the backup bucket (two S3 services with separate credentials), and age.

FILES_BUCKET="submission-files"
PG_IMAGE="${PG_IMAGE:-public.ecr.aws/docker/library/postgres:17}"
ALPINE_IMAGE="${ALPINE_IMAGE:-public.ecr.aws/docker/library/alpine:3}"
PGSSLMODE="${PGSSLMODE:-require}"

for _tool in docker aws; do
	command -v "$_tool" >/dev/null || { echo "$_tool is required" >&2; exit 1; }
done
. "$DR_DIR/images.sh"

# macOS has shasum, Linux has sha256sum; either will do.
sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# sql <query>: unaligned, tuples only, tab separated. Reads stdin, for \copy.
sql() {
	docker run --rm -i --add-host=host.docker.internal:host-gateway \
		-e PGURL="$(printf '%s' "$DB_URL" | sed -E 's#@(127\.0\.0\.1|localhost)([:/])#@host.docker.internal\2#')" \
		-e PGSSLMODE="$PGSSLMODE" -e PGCONNECT_TIMEOUT=15 -e Q="$1" \
		"$PG_IMAGE" bash -c 'psql "$PGURL" -X -q -tA -F "$(printf "\t")" -v ON_ERROR_STOP=1 -c "$Q"'
}

# A hosted project's storage address and region are both in its pooler URL, so
# they need no secrets of their own. A local stack has to be given them.
resolve_storage() {
	local ref region
	if [ -z "${STORAGE_ENDPOINT:-}" ]; then
		ref="$(printf '%s' "$DB_URL" | sed -nE 's#^postgres(ql)?://postgres\.([a-z0-9]+):.*#\2#p')"
		[ -n "$ref" ] || { echo "cannot tell the project from the database URL; set STORAGE_ENDPOINT" >&2; return 1; }
		STORAGE_ENDPOINT="https://$ref.storage.supabase.co/storage/v1/s3"
	fi
	if [ -z "${STORAGE_REGION:-}" ]; then
		region="$(printf '%s' "$DB_URL" | sed -nE 's#.*@aws-[0-9]+-([a-z0-9-]+)\.pooler\.supabase\.com.*#\1#p')"
		[ -n "$region" ] || { echo "cannot tell the region from the database URL; set STORAGE_REGION" >&2; return 1; }
		STORAGE_REGION="$region"
	fi
}

# Newer CLIs send integrity headers that S3-compatible services do not all accept.
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required
export AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
# Otherwise a laptop's own AWS profile could be mixed in.
export AWS_PAGER="" AWS_EC2_METADATA_DISABLED=true

storage() { # the Supabase project's files
	AWS_ACCESS_KEY_ID="$STORAGE_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$STORAGE_SECRET_ACCESS_KEY" \
		AWS_DEFAULT_REGION="$STORAGE_REGION" aws --endpoint-url "$STORAGE_ENDPOINT" "$@"
}
backups() { # the bucket backups are kept in
	AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_ACCESS_KEY" \
		AWS_DEFAULT_REGION="${BACKUP_S3_REGION:-auto}" aws --endpoint-url "$BACKUP_S3_ENDPOINT" "$@"
}

# list_backups <target>: "<month> <id> <encrypted size>" for every copy held, oldest month first.
list_backups() {
	backups s3api list-objects-v2 --bucket "$BACKUP_S3_BUCKET" --prefix "$1/files/" \
		--query 'Contents[].[Key,Size]' --output text |
		sed -nE "s#^$1/files/([0-9]{4}-[0-9]{2})/([0-9a-f-]{36})\.age[[:space:]]+([0-9]+)\$#\1 \2 \3#p" | sort
}

# age, from this machine or a container that stays up for the run. Paths must be under $WORK.
AGE_CONTAINER=""
age_start() {
	command -v age >/dev/null 2>&1 && return 0
	pull_image "$ALPINE_IMAGE"
	AGE_CONTAINER="$(docker run -d --rm -v "$WORK:$WORK" "$ALPINE_IMAGE" sleep 21600)"
	docker exec "$AGE_CONTAINER" apk add --no-cache age >/dev/null
}
age_run() {
	if [ -z "$AGE_CONTAINER" ]; then age "$@"; return; fi
	# Written by root in there, so hand it back.
	docker exec "$AGE_CONTAINER" age "$@" && docker exec "$AGE_CONTAINER" chown -R "$(id -u):$(id -g)" "$WORK"
}
age_stop() { [ -z "$AGE_CONTAINER" ] || docker rm -f "$AGE_CONTAINER" >/dev/null 2>&1 || true; }
