#!/usr/bin/env bash
# Verify the backup checksum and restore into a SEPARATE disposable target.
# Never touches the working database or its volume.
#
# usage: scripts/restore.sh [BACKUP] [--keep]
#   default BACKUP: backups/td03.dump (with BACKUP.sha256 beside it)
#   --keep          leave the disposable restore container/volume for inspection
#
# The disposable target: new labelled volume + PostgreSQL container with
# --network none and no published port. It reuses the read-only secret volume
# so no new password is created. It is removed only after every check passes;
# on failure it is kept, together with the dump, for diagnosis.
set -Eeuo pipefail
. "$(dirname -- "$0")/td03-common.sh"

backup="$APP_ROOT/backups/td03.dump"
keep=0
for argument in "$@"; do
  case "$argument" in
    --keep) keep=1 ;;
    -*) die "unknown option $argument" ;;
    *) backup="$argument" ;;
  esac
done
[[ -s "$backup" && -s "$backup.sha256" ]] || die "need $backup and $backup.sha256 (run scripts/backup.sh)"

# 1. Integrity before anything else.
( cd -- "$(dirname -- "$backup")" && sha256sum --check --strict -- "$(basename -- "$backup").sha256" ) \
  || die "checksum mismatch: keep the dump and investigate; nothing was restored"
note "PASS checksum"

# 2. Working database fingerprint before the test.
working_fingerprint() {
  td03_psql -c "SELECT count(*) || ' rows, md5 ' || coalesce(md5(string_agg(id || '|' || name || '|' || created_at, ',' ORDER BY id)), '-') FROM items"
}
td03_owned container "$TD03_DB_CONTAINER" || die "working database $TD03_DB_CONTAINER not found"
working_id="$(docker inspect --format '{{.Id}} started={{.State.StartedAt}}' "$TD03_DB_CONTAINER")"
working_before="$(working_fingerprint)"
note "working DB before: $working_before ($working_id)"

# 3. Disposable target; refuse to reuse leftovers silently.
docker container inspect "$TD03_RESTORE_CONTAINER" >/dev/null 2>&1 \
  && die "$TD03_RESTORE_CONTAINER already exists (previous failed test?); inspect it, then remove it by name"
docker volume inspect "$TD03_RESTORE_VOLUME" >/dev/null 2>&1 \
  && die "$TD03_RESTORE_VOLUME already exists; inspect it, then remove it by name"
restore_labels=("${TD03_LABELS[@]}" --label course.purpose=restore-test)
docker volume create "${restore_labels[@]}" "$TD03_RESTORE_VOLUME" >/dev/null
docker run --detach --name "$TD03_RESTORE_CONTAINER" \
  --network none \
  "${restore_labels[@]}" \
  --memory 512m --cpus 1.0 --pids-limit 200 \
  --env "POSTGRES_DB=$TD03_POSTGRES_DB" \
  --env "POSTGRES_USER=$TD03_POSTGRES_USER" \
  --env "POSTGRES_PASSWORD_FILE=$TD03_SECRET_PATH" \
  --mount "type=volume,source=$TD03_RESTORE_VOLUME,target=/var/lib/postgresql/data" \
  --mount "type=volume,source=$TD03_SECRET_VOLUME,target=/run/secrets,readonly" \
  "$POSTGRES_IMAGE" >/dev/null
note "started disposable $TD03_RESTORE_CONTAINER (network none, no port) on new volume $TD03_RESTORE_VOLUME"

restore_psql() {
  docker exec -i "$TD03_RESTORE_CONTAINER" psql -v ON_ERROR_STOP=1 -X -q -t -A \
    -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" "$@"
}
for attempt in $(seq 1 60); do
  docker exec "$TD03_RESTORE_CONTAINER" pg_isready -q -h 127.0.0.1 -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" 2>/dev/null && break
  [[ "$attempt" -lt 60 ]] || die "disposable PostgreSQL not ready; kept $TD03_RESTORE_CONTAINER for diagnosis"
  sleep 1
done
[[ "$(restore_psql -c "SELECT to_regclass('public.items') IS NULL")" == t ]] \
  || die "disposable target is not empty; kept for diagnosis"
note "PASS disposable target is empty before restore"

# 4. Restore (timed). Checksum verified again immediately before use.
( cd -- "$(dirname -- "$backup")" && sha256sum --check --status --strict -- "$(basename -- "$backup").sha256" ) \
  || die "checksum changed between checks; kept target"
started_ns="$(date +%s%N)"
docker exec -i "$TD03_RESTORE_CONTAINER" pg_restore --exit-on-error --no-owner --no-privileges \
  -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" < "$backup" \
  || die "pg_restore failed; kept the dump and $TD03_RESTORE_CONTAINER for diagnosis"
elapsed_ms=$(( ($(date +%s%N) - started_ns) / 1000000 ))
note "PASS pg_restore completed in ${elapsed_ms} ms"

# 5. Compare records: restored rows vs. the working database.
note "restored rows (id | name | created_at):"
restore_psql -c "SELECT id, name, created_at FROM items ORDER BY id"
restored_fingerprint="$(restore_psql -c "SELECT count(*) || ' rows, md5 ' || coalesce(md5(string_agg(id || '|' || name || '|' || created_at, ',' ORDER BY id)), '-') FROM items")"
note "restored:          $restored_fingerprint"
note "working (current): $working_before"
if [[ "$restored_fingerprint" == "$working_before" ]]; then
  note "MATCH restored records equal the working records"
else
  note "DIFFERENT: expected if rows were written or deleted after the backup; compare the listings above"
fi

# 6. Working database untouched?
working_after="$(working_fingerprint)"
[[ "$(docker inspect --format '{{.Id}} started={{.State.StartedAt}}' "$TD03_DB_CONTAINER")" == "$working_id" ]] \
  || die "working container identity changed during the test"
[[ "$working_after" == "$working_before" ]] || die "working data changed during the test (concurrent writes?)"
note "PASS working DB unchanged: same container, same start time, same fingerprint"

# 7. Clean up only the exact disposable objects, only after success.
if [[ "$keep" == 1 ]]; then
  note "--keep: leaving $TD03_RESTORE_CONTAINER and $TD03_RESTORE_VOLUME"
else
  purpose="$(docker inspect --format '{{ index .Config.Labels "course.purpose" }}' "$TD03_RESTORE_CONTAINER")"
  [[ "$purpose" == restore-test ]] || die "refusing to remove $TD03_RESTORE_CONTAINER: unexpected label"
  docker rm --force "$TD03_RESTORE_CONTAINER" >/dev/null
  docker volume rm "$TD03_RESTORE_VOLUME" >/dev/null
  note "removed disposable $TD03_RESTORE_CONTAINER and $TD03_RESTORE_VOLUME"
fi
