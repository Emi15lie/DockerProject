#!/usr/bin/env bash
# Create a bounded custom-format PostgreSQL backup, validate it, record its checksum.
#
# usage: scripts/backup.sh [OUTPUT]      default OUTPUT: backups/td03.dump
# Writes OUTPUT and OUTPUT.sha256. Refuses to overwrite an existing backup.
# Reads the working database only; never modifies it.
set -Eeuo pipefail
. "$(dirname -- "$0")/td03-common.sh"

output="${1:-$APP_ROOT/backups/td03.dump}"
[[ -e "$output" ]] && die "$output already exists; choose a new name instead of overwriting a backup"
mkdir -p "$(dirname -- "$output")"
td03_require_ignored "$output"
td03_owned container "$TD03_DB_CONTAINER" || die "working database container $TD03_DB_CONTAINER is not running"

partial="$output.partial"
trap 'rm -f -- "$partial"' EXIT

note "pg_dump --format=custom from $TD03_DB_CONTAINER"
started="$(date +%s)"
( umask 077
  timeout 300 docker exec "$TD03_DB_CONTAINER" \
    pg_dump --format=custom --no-owner --no-privileges \
      -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" > "$partial" )
mv -- "$partial" "$output"
trap - EXIT
note "dump finished in $(( $(date +%s) - started ))s"

# Check 1: non-empty file.
test -s "$output" || die "backup is empty"
note "PASS non-empty: $(wc -c < "$output") bytes"

# Check 2: the archive is readable and contains the items table data.
listing="$(docker exec -i "$TD03_DB_CONTAINER" pg_restore --list < "$output")" \
  || die "pg_restore --list could not read the archive"
grep -q 'TABLE DATA public items' <<<"$listing" || die "archive has no TABLE DATA for public.items"
note "PASS archive listing: $(grep -c '^[0-9]' <<<"$listing") entries, includes TABLE DATA public items"

# Check 3: checksum recorded next to the file (relative name, so sha256sum -c
# works from the backup directory).
( cd -- "$(dirname -- "$output")" && sha256sum -- "$(basename -- "$output")" > "$(basename -- "$output").sha256" )
note "SHA-256: $(cat -- "$output.sha256")"

# What the backup should contain, for later comparison with the restore.
note "rows captured (id | name | created_at):"
td03_psql -c "SELECT id, name, created_at FROM items ORDER BY id"
