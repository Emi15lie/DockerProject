#!/usr/bin/env bash
# Deploy exactly one immutable API release; recover to the recorded release if
# the candidate fails verification. Never builds. Only delivery-api changes;
# PostgreSQL, its data volume and the proxy are left in place.
#
#   scripts/deploy.sh --initialize P   record the RUNNING, verified release P
#                                      as current (one-time state transition)
#   scripts/deploy.sh D                deploy candidate D (current becomes previous)
#
# State (gitignored) in deploy/state/:
#   current-image, previous-image      one digest each, written atomically
#   pending-operation                  present while an operation is in flight;
#                                      a leftover file means "inspect before retrying"
#   last-failed-image, history.log
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

usage() { echo "usage: $0 [--initialize] $DELIVERY_REGISTRY/<owner>/<repo>/delivery-api@sha256:<64 hex>" >&2; exit 2; }
mode=deploy
if [[ "${1:-}" == --initialize ]]; then mode=initialize; shift; fi
(($# == 1)) || usage
candidate="$1"
is_digest_ref "$candidate" \
  || die "refusing '$candidate': only an immutable $DELIVERY_REGISTRY/...@sha256:<64 hex> reference is deployable (tags can move)"

state="$DELIVERY_STATE_DIR"
mkdir -p -- "$state"
pending="$state/pending-operation"
[[ ! -e "$pending" ]] || die "an operation is pending: $(tr '\n' ' ' < "$pending")- inspect $pending and resolve it before retrying"
history() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$state/history.log"; }

# Verify that IMAGE is what runs and behaves as IMAGE: running digest, full
# OCI revision reported by /version, smoke, and the host publication contract.
verify_release() {
  local image="$1" revision bindings host_ip
  revision="$(oci_revision "$image")"
  [[ "$revision" =~ ^[a-f0-9]{40}$ ]] || { echo "no full OCI revision on $image" >&2; return 1; }
  [[ "$(running_image)" == "$image" ]] || { echo "running image is not $image" >&2; return 1; }
  EXPECTED_GIT_SHA="$revision" bash "$APP_ROOT/scripts/smoke.sh" || return 1
  bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$(service_id delivery-api)")"
  [[ "$bindings" == "{}" || "$bindings" == "null" ]] || { echo "API publishes host ports: $bindings" >&2; return 1; }
  for host_ip in $(docker inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}} {{end}}{{end}}' "$(service_id proxy)"); do
    [[ "$host_ip" == 127.0.0.1 ]] || { echo "proxy bound to $host_ip" >&2; return 1; }
  done
  note "verified: $image runs, /version git_sha=$revision, smoke PASS, publication contract PASS"
}

# Obtain IMAGE by pulling, never by building. A digest names content, so an
# image already present locally under that digest IS that content: skip the
# registry (recovery to P must not depend on a live private-package login).
ensure_local() {
  if docker image inspect "$1" >/dev/null 2>&1; then
    note "already present locally (content-addressed): $1"
    return 0
  fi
  note "pulling $1"
  docker pull --platform "$COURSE_IMAGE_PLATFORM" "$1" >/dev/null || return 1
}

# ---------------------------------------------------------------- initialize
if [[ "$mode" == initialize ]]; then
  [[ ! -s "$state/current-image" ]] || die "already initialized: current-image is $(cat -- "$state/current-image")"
  docker image inspect "$candidate" >/dev/null 2>&1 || ensure_local "$candidate" || die "cannot obtain $candidate"
  [[ "$(running_image)" == "$candidate" ]] || die "--initialize records the running release; running is $(running_image || echo none)"
  verify_release "$candidate" || die "running release failed verification; not recording it"
  write_state current-image "$candidate"
  history "initialize current=$candidate"
  pass "initialized: current-image = $candidate"
  exit 0
fi

# -------------------------------------------------------------------- deploy
[[ -s "$state/current-image" ]] || die "no current release recorded; run: $0 --initialize <running digest>"
previous="$(cat -- "$state/current-image")"
is_digest_ref "$previous" || die "recorded current release is not a digest: $previous"
[[ "$candidate" != "$previous" ]] || die "$candidate is already the current release"
[[ "$(running_image)" == "$previous" ]] || die "running API ($(running_image || echo none)) differs from recorded current ($previous); reconcile first"

printf 'operation=deploy\nfrom=%s\nto=%s\nstarted_at_utc=%s\nstatus=in-progress\n' \
  "$previous" "$candidate" "$(date -u +%FT%TZ)" > "$pending"
history "deploy start from=$previous to=$candidate"

# Pre-activation checks: nothing has changed yet if these fail.
if ! ensure_local "$candidate"; then
  rm -f -- "$pending"; history "deploy aborted: pull failed to=$candidate"
  die "cannot pull $candidate (registry access?); nothing changed"
fi
candidate_revision="$(oci_revision "$candidate")"
if [[ ! "$candidate_revision" =~ ^[a-f0-9]{40}$ ]]; then
  rm -f -- "$pending"; history "deploy aborted: no OCI revision to=$candidate"
  die "$candidate has no full OCI revision label; nothing changed"
fi
note "candidate revision $candidate_revision"

# Activate: only delivery-api is recreated.
if recreate_api "$candidate" && verify_release "$candidate"; then
  write_state previous-image "$previous"
  write_state current-image "$candidate"
  rm -f -- "$pending"
  history "deploy success current=$candidate previous=$previous"
  pass "deployed $candidate (previous: $previous)"
  exit 0
fi

# Candidate failed: bounded recovery to the recorded release.
note "candidate FAILED verification; recovering to $previous"
sed -i 's/^status=.*/status=recovering/' "$pending"
if ensure_local "$previous" && recreate_api "$previous" && verify_release "$previous"; then
  write_state last-failed-image "$candidate"
  rm -f -- "$pending"
  history "deploy failed to=$candidate; recovered current=$previous"
  die "candidate $candidate rejected; recovered to $previous (current-image unchanged)"
fi
sed -i 's/^status=.*/status=recovery-failed/' "$pending"
history "deploy failed to=$candidate; RECOVERY FAILED"
printf 'FAIL: candidate and recovery both failed; %s left for review. Database volume untouched.\n' "$pending" >&2
exit 3
