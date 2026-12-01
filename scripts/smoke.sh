#!/usr/bin/env bash
set -Eeuo pipefail

BASE_URL="${BASE_URL:-http://127.0.0.1:${COURSE_HTTP_PORT:-8080}}"

# Windows: "python3" can be the Microsoft Store stub; use a Python that runs.
if [[ -z "${PYTHON:-}" ]]; then
  for PYTHON in python3 python; do
    "$PYTHON" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1 && break
    PYTHON=""
  done
fi
[[ -n "${PYTHON:-}" ]] || { echo "ERROR: no working Python 3 (python3/python)" >&2; exit 1; }

assert_json_field() {
  local endpoint="$1"
  local field="$2"
  local expected="$3"
  local body
  body="$(curl --fail --silent --show-error --max-time 5 "${BASE_URL}${endpoint}")"
  "$PYTHON" - "${body}" "${field}" "${expected}" <<'PY'
import json
import sys

payload = json.loads(sys.argv[1])
field, expected = sys.argv[2], sys.argv[3]
actual = payload.get(field)
if str(actual) != expected:
    raise SystemExit(f"{field}: expected {expected!r}, observed {actual!r}")
PY
}

assert_json_field "/healthz" "status" "ok"
assert_json_field "/readyz" "status" "ready"
assert_json_field "/version" "application" "delivery-api"
if [[ -n "${EXPECTED_GIT_SHA:-}" ]]; then
  if [[ ! "${EXPECTED_GIT_SHA}" =~ ^[a-f0-9]{40}$ ]]; then
    echo "ERROR: EXPECTED_GIT_SHA must be a full lowercase 40-character Git SHA" >&2
    exit 1
  fi
  assert_json_field "/version" "git_sha" "${EXPECTED_GIT_SHA}"
fi

echo "PASS: liveness, readiness, and release-identity checks succeeded"
