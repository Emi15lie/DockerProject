#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are used by the scripts sourcing this file
# Shared helpers for the Compose stack (TD04-TD06). Source it; creates nothing.
#
# Image resolution order (first match wins):
#   1. DELIVERY_API_IMAGE already in the environment (explicit beats implicit)
#   2. deploy/state/current-image   (written by deploy.sh / rollback.sh, TD06)
#   3. release.env                   (TD02 record)

. "$(dirname -- "${BASH_SOURCE[0]}")/course-env.sh" || return 1
export MSYS_NO_PATHCONV=1
cd -- "$APP_ROOT" || return 1

DELIVERY_STATE_DIR="${DELIVERY_STATE_DIR:-$APP_ROOT/deploy/state}"
# Registry host accepted as immutable. Override ONLY for a disposable local
# registry replay (e.g. localhost:5000); production contract is ghcr.io.
DELIVERY_REGISTRY="${DELIVERY_REGISTRY:-ghcr.io}"
export COURSE_HTTP_PORT="${COURSE_HTTP_PORT:-$COURSE_PROXY_PORT}"
BASE_URL="${BASE_URL:-http://127.0.0.1:$COURSE_HTTP_PORT}"
export BASE_URL

die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
note() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
pass() { printf 'PASS: %s\n' "$*"; }

# A working Python 3 (on Windows "python3" may be the Microsoft Store stub).
delivery_python() {
  local candidate
  for candidate in "${PYTHON:-}" python3 python; do
    [[ -n "$candidate" ]] || continue
    if "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
      printf '%s' "$candidate"; return 0
    fi
  done
  return 1
}
PYTHON="$(delivery_python)" || die "no working Python 3 found (python3/python)"
export PYTHON

# ghcr.io/<lower-case path>@sha256:<64 hex>, nothing else.
is_digest_ref() {
  local registry_re="${DELIVERY_REGISTRY//./\\.}"
  [[ "$1" =~ ^${registry_re}/[a-z0-9][a-z0-9._/-]*@sha256:[a-f0-9]{64}$ ]]
}

resolve_image() {
  if [[ -n "${DELIVERY_API_IMAGE:-}" ]]; then
    printf '%s' "$DELIVERY_API_IMAGE"
  elif [[ -s "$DELIVERY_STATE_DIR/current-image" ]]; then
    cat -- "$DELIVERY_STATE_DIR/current-image"
  elif [[ -s "$APP_ROOT/release.env" ]]; then
    sed -n 's/^DELIVERY_API_IMAGE=//p' "$APP_ROOT/release.env" | tail -n 1
  else
    return 1
  fi
}

# Full OCI revision label of a local image (pull first if needed).
oci_revision() {
  docker image inspect --format '{{ index .Config.Labels "org.opencontainers.image.revision" }}' "$1"
}

# docker compose with DELIVERY_API_IMAGE resolved for interpolation (the model
# requires it even for read-only commands such as ps).
dc() {
  local image="${DELIVERY_API_IMAGE:-}"
  [[ -n "$image" ]] || image="$(resolve_image 2>/dev/null)" || image=""
  DELIVERY_API_IMAGE="${image:-unresolved.invalid/none@sha256:0000000000000000000000000000000000000000000000000000000000000000}" \
    docker compose "$@"
}
service_id() { dc ps --quiet "$1"; }
running_image() {
  local id; id="$(service_id delivery-api)"
  [[ -n "$id" ]] || return 1
  docker inspect --format '{{.Config.Image}}' "$id"
}

# GET a path through the proxy; prints body; non-zero on HTTP >= 400.
http_get() { curl --fail --silent --show-error --max-time 10 "$BASE_URL$1"; }

# json_field JSON FIELD -> value (empty if missing)
json_field() {
  "$PYTHON" -c 'import json,sys; v=json.loads(sys.argv[1]).get(sys.argv[2]); print("" if v is None else v)' "$1" "$2"
}

# Recreate only the API with IMAGE, wait for health. Data/secret untouched.
recreate_api() {
  DELIVERY_API_IMAGE="$1" docker compose up --detach --no-build --no-deps \
    --force-recreate --wait --wait-timeout 120 delivery-api
}

# Atomic single-line state write.
write_state() {
  local name="$1" value="$2"
  mkdir -p -- "$DELIVERY_STATE_DIR"
  printf '%s\n' "$value" > "$DELIVERY_STATE_DIR/.$name.tmp"
  mv -f -- "$DELIVERY_STATE_DIR/.$name.tmp" "$DELIVERY_STATE_DIR/$name"
}
