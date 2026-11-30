#!/usr/bin/env bash
# Prepare only our labelled course resources and the file-secret permissions
# for the Compose stack; reject conflicting foreign objects.
#
# Creates (or verifies) the two external volumes the Compose model adopts:
#   docker-delivery_pgdata, docker-delivery_course-secret (+ password file)
# Same logic as TD03 (scripts/td03-prepare.sh) without the TD03 network.
# Safe to re-run: existing labelled volumes and the existing password are kept.
set -Eeuo pipefail
export TD03_SKIP_NETWORK=1
export TD03_DATA_VOLUME="${DELIVERY_PGDATA_VOLUME:-${TD03_DATA_VOLUME:-docker-delivery_pgdata}}"
export TD03_SECRET_VOLUME="${DELIVERY_SECRET_VOLUME:-${TD03_SECRET_VOLUME:-docker-delivery_course-secret}}"
exec bash "$(dirname -- "$0")/td03-prepare.sh"
