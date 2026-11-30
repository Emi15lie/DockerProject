#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are used by the scripts sourcing this file
# Shared TD03 names and helpers. Source it; it creates nothing by itself.
#
# Every name can be overridden from the environment so a reviewer can replay
# the same definitions on disposable objects without touching the real ones
# (e.g. TD03_NETWORK=review-td03 ...). Keep the defaults for your own work:
# TD04 adopts docker-delivery_pgdata and docker-delivery_course-secret.

. "$(dirname -- "${BASH_SOURCE[0]}")/course-env.sh" || return 1

# Git Bash on Windows rewrites arguments that look like POSIX paths
# (/run/secrets -> C:/Program Files/Git/run/secrets). Disable that for docker.
export MSYS_NO_PATHCONV=1

TD03_NETWORK="${TD03_NETWORK:-td03-private}"
# From TD04 on, PostgreSQL is the Compose service: backup.sh / restore.sh use
# its container automatically. Before that, the TD03 container named postgres.
if [[ -z "${TD03_DB_CONTAINER:-}" ]]; then
  TD03_DB_CONTAINER="$(cd -- "$APP_ROOT" && DELIVERY_API_IMAGE="${DELIVERY_API_IMAGE:-placeholder.invalid/x@sha256:0}" \
    docker compose ps --quiet postgres 2>/dev/null || true)"
  TD03_DB_CONTAINER="${TD03_DB_CONTAINER:-postgres}"
fi
TD03_API_CONTAINER="${TD03_API_CONTAINER:-delivery-api}"
TD03_DATA_VOLUME="${TD03_DATA_VOLUME:-docker-delivery_pgdata}"
TD03_SECRET_VOLUME="${TD03_SECRET_VOLUME:-docker-delivery_course-secret}"
TD03_RESTORE_CONTAINER="${TD03_RESTORE_CONTAINER:-td03-restore-check}"
TD03_RESTORE_VOLUME="${TD03_RESTORE_VOLUME:-td03-restore-check-data}"

TD03_SECRET_HOST_FILE="${TD03_SECRET_HOST_FILE:-$APP_ROOT/secrets/postgres_password.txt}"
TD03_SECRET_PATH=/run/secrets/postgres_password.txt
TD03_POSTGRES_DB="${POSTGRES_DB:-delivery}"
TD03_POSTGRES_USER="${POSTGRES_USER:-delivery}"

# postgres:16-alpine runs PostgreSQL as UID 70; our API image runs as 10001.
# The password file is group-owned by a dedicated "secret reader" group 20001
# (the course's TD5 leak check reads it with --group-add 20001). Only processes
# explicitly given that supplementary group can read it: the API gets
# --group-add 20001; the API's own primary group 10001 gets nothing.
TD03_POSTGRES_UID=70
TD03_SECRET_GID=20001

TD03_LABELS=(--label course.lab=TD03 --label "course.environment=$COURSE_ENVIRONMENT_LABEL")

die() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
note() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

# Refuse to reuse an object unless it carries our course label.
# usage: td03_owned <container|network|volume> NAME  -> 0 ours, 1 absent; dies if foreign
td03_owned() {
  local kind="$1" name="$2" env_label labels_field=.Labels
  [[ "$kind" == container ]] && labels_field=.Config.Labels
  docker "$kind" inspect "$name" >/dev/null 2>&1 || return 1
  env_label="$(docker "$kind" inspect --format "{{ index $labels_field \"course.environment\" }}" "$name")"
  [[ "$env_label" == "$COURSE_ENVIRONMENT_LABEL" ]] \
    || die "$kind '$name' exists but is not labelled course.environment=$COURSE_ENVIRONMENT_LABEL; it is not ours"
  return 0
}

# Host path usable by native Windows programs (docker.exe, git.exe) under Git
# Bash, where MSYS_NO_PATHCONV=1 disables automatic /c/... conversion.
host_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# Fail unless PATH is ignored by Git (secrets, backups must never be committed).
td03_require_ignored() {
  git -C "$(host_path "$APP_ROOT")" check-ignore -q "$(host_path "$1")" \
    || die "$1 is not ignored by Git; fix .gitignore before writing it"
}

# psql inside the working database container (local socket, no password shown).
td03_psql() {
  docker exec -i "$TD03_DB_CONTAINER" psql -v ON_ERROR_STOP=1 -X -q -t -A \
    -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" "$@"
}

# Run curl from a throwaway peer on the private network (no host port needed).
td03_peer_curl() {
  docker run --rm --network "$TD03_NETWORK" "${TD03_LABELS[@]}" "$CURL_IMAGE" \
    --silent --show-error --max-time 5 "$@"
}
