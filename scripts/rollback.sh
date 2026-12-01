#!/usr/bin/env bash
# Roll the API back to the recorded previous immutable release P.
# Not a restart: P is pulled, activated, identity-checked (/version = P's OCI
# revision) and regression-tested; only then are current/previous exchanged.
# Application rollback does NOT rewind PostgreSQL data.
#
#   scripts/rollback.sh
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

state="$DELIVERY_STATE_DIR"
pending="$state/pending-operation"
history() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$state/history.log"; }

[[ ! -e "$pending" ]] || die "an operation is pending: $(tr '\n' ' ' < "$pending")- inspect $pending and resolve it before rolling back"
[[ -s "$state/current-image" && -s "$state/previous-image" ]] \
  || die "need deploy/state/current-image and previous-image (recorded by deploy.sh)"
current="$(cat -- "$state/current-image")"
previous="$(cat -- "$state/previous-image")"
is_digest_ref "$current" || die "current-image is not an immutable digest: $current"
is_digest_ref "$previous" || die "previous-image is not an immutable digest: $previous"
[[ "$current" != "$previous" ]] || die "current and previous are the same release"
running="$(running_image)" || die "delivery-api is not running"
[[ "$running" == "$current" ]] || die "running API ($running) differs from recorded current ($current); reconcile first"

printf 'operation=rollback\nfrom=%s\nto=%s\nstarted_at_utc=%s\nstatus=in-progress\n' \
  "$current" "$previous" "$(date -u +%FT%TZ)" > "$pending"
history "rollback start from=$current to=$previous"

fail() {
  sed -i "s/^status=.*/status=failed: $1/" "$pending"
  history "rollback FAILED ($1) from=$current to=$previous"
  die "rollback failed: $1. $pending left for review; database volume untouched."
}

# Digest = content: a local copy under this digest is the release itself.
if docker image inspect "$previous" >/dev/null 2>&1; then
  note "previous release present locally (content-addressed): $previous"
else
  note "pulling previous release $previous"
  docker pull --platform "$COURSE_IMAGE_PLATFORM" "$previous" >/dev/null || fail "cannot pull previous release"
fi
previous_revision="$(oci_revision "$previous")"
[[ "$previous_revision" =~ ^[a-f0-9]{40}$ ]] || fail "previous release has no full OCI revision"

note "activating $previous (revision $previous_revision); API only"
recreate_api "$previous" >/dev/null 2>&1 || fail "previous release did not become healthy"
[[ "$(running_image)" == "$previous" ]] || fail "running image is not the previous release"
EXPECTED_GIT_SHA="$previous_revision" bash "$APP_ROOT/scripts/smoke.sh" || fail "smoke failed on previous release"
DELIVERY_API_IMAGE="$previous" EXPECTED_GIT_SHA="$previous_revision" \
  bash "$APP_ROOT/scripts/regression.sh" || fail "regression failed on previous release"

# Exchange only after recovery is proven.
write_state current-image "$previous"
write_state previous-image "$current"
rm -f -- "$pending"
history "rollback success current=$previous previous=$current"
pass "rolled back to $previous (git $previous_revision); $current recorded as previous"
