#!/usr/bin/env bash
# Regression: running application, isolation, persistence and release identity.
# Exits non-zero on the first failed check.
#
#   DELIVERY_API_IMAGE  expected image (default: deploy/state -> release.env)
#   EXPECTED_GIT_SHA    expected /version git_sha (default: image OCI revision)
#   REGRESSION_TD03_MARKER  item name created in TD03 that must still exist
#                       (default td03-api-marker; set empty to skip, and say so)
#
# NOTE: this test RECREATES the API container (persistence check), using the
# expected image. That is why TD06 passes DELIVERY_API_IMAGE explicitly.
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

expected_image="$(resolve_image)" || die "no expected image (DELIVERY_API_IMAGE / deploy/state / release.env)"
is_digest_ref "$expected_image" || die "expected image is not an immutable $DELIVERY_REGISTRY digest: $expected_image"
note "expected image: $expected_image"

# 1. Identity: the running API is exactly the expected digest.
actual_image="$(running_image)" || die "delivery-api is not running"
[[ "$actual_image" == "$expected_image" ]] || die "running image $actual_image != expected $expected_image"
pass "running API image is the expected digest"

expected_sha="${EXPECTED_GIT_SHA:-$(oci_revision "$expected_image")}"
[[ "$expected_sha" =~ ^[a-f0-9]{40}$ ]] || die "expected Git SHA is not a full 40-hex revision: '$expected_sha'"

# 2. Behavior through the proxy (the only published entry point).
[[ "$(json_field "$(http_get /healthz)" status)" == ok ]] || die "/healthz status != ok"
[[ "$(json_field "$(http_get /readyz)" status)" == ready ]] || die "/readyz status != ready"
observed_sha="$(json_field "$(http_get /version)" git_sha)"
[[ "$observed_sha" == "$expected_sha" ]] || die "/version git_sha: expected $expected_sha, observed $observed_sha"
pass "healthz ok, readyz ready, /version git_sha = $expected_sha"

# 3. Isolation: only the proxy is published, and only on 127.0.0.1.
for service in delivery-api postgres; do
  bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$(service_id "$service")")"
  [[ "$bindings" == "{}" || "$bindings" == "null" ]] || die "$service publishes host ports: $bindings"
done
proxy_hosts="$(docker inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}} {{end}}{{end}}' "$(service_id proxy)")"
[[ -n "${proxy_hosts// /}" ]] || die "proxy publishes nothing"
for host_ip in $proxy_hosts; do
  [[ "$host_ip" == 127.0.0.1 ]] || die "proxy bound to $host_ip (only 127.0.0.1 allowed)"
done
pass "API and PostgreSQL unpublished; proxy on 127.0.0.1 only"

# 4. TD03 data still present.
marker="${REGRESSION_TD03_MARKER-td03-api-marker}"
if [[ -n "$marker" ]]; then
  "$PYTHON" -c 'import json,sys; sys.exit(0 if any(i["name"]==sys.argv[2] for i in json.loads(sys.argv[1])["items"]) else 1)' \
    "$(http_get /api/items)" "$marker" || die "TD03 marker item '$marker' not found"
  pass "TD03 marker '$marker' present"
else
  note "WARNING: TD03 marker check skipped (REGRESSION_TD03_MARKER empty)"
fi

# 5. Persistence across API recreation: write, recreate, read back.
name="regression-$(date -u +%Y%m%dT%H%M%SZ)"
created="$(curl --fail --silent --show-error --max-time 10 -X POST \
  -H 'Content-Type: application/json' -d "{\"name\":\"$name\"}" "$BASE_URL/api/items")" \
  || die "POST /api/items failed"
item_id="$(json_field "$created" id)"
[[ "$item_id" =~ ^[0-9]+$ ]] || die "POST /api/items returned no id: $created"
before_id="$(service_id delivery-api)"
note "created item $item_id ($name); recreating API container ${before_id:0:12}"
recreate_api "$expected_image" >/dev/null 2>&1 || die "API did not become healthy after recreation"
after_id="$(service_id delivery-api)"
[[ "$after_id" != "$before_id" ]] || die "API container was not recreated"
[[ "$(running_image)" == "$expected_image" ]] || die "recreated API runs an unexpected image"
read_back="$(http_get "/api/items/$item_id")" || die "item $item_id missing after recreation"
[[ "$(json_field "$read_back" name)" == "$name" ]] || die "item $item_id changed after recreation"
pass "item $item_id survived API recreation (${before_id:0:12} -> ${after_id:0:12})"

echo "PASS: regression (identity, behavior, isolation, TD03 data, persistence)"
