#!/usr/bin/env bash
# TD03 step 2: repeatable definition of PostgreSQL + API on the private network.
# No host port is published for either service. Run td03-prepare.sh first.
# Re-running after td03-down.sh recreates new containers on the same volumes.
set -Eeuo pipefail
. "$(dirname -- "$0")/td03-common.sh"

# --- API image: the exact registry digest recorded in TD02 -------------------
if [[ -f "$APP_ROOT/release.env" ]]; then
  . "$APP_ROOT/release.env"
elif [[ "${TD03_ALLOW_UNPUBLISHED_IMAGE:-}" != 1 ]]; then
  die "release.env is missing; record your TD02 GHCR digest first"
fi
case "${DELIVERY_API_IMAGE:-}" in
  ghcr.io/*@sha256:*) ;;
  *)
    # Escape hatch only for a documented BLOCKED registry gate.
    [[ "${TD03_ALLOW_UNPUBLISHED_IMAGE:-}" == 1 ]] \
      || die "DELIVERY_API_IMAGE must be ghcr.io/...@sha256:... (got '${DELIVERY_API_IMAGE:-}')"
    note "WARNING: using unpublished image $DELIVERY_API_IMAGE; record TD02 registry gate as BLOCKED"
    ;;
esac

# --- Preconditions -----------------------------------------------------------
td03_owned network "$TD03_NETWORK" || die "network $TD03_NETWORK missing; run scripts/td03-prepare.sh"
td03_owned volume "$TD03_DATA_VOLUME" || die "volume $TD03_DATA_VOLUME missing; run scripts/td03-prepare.sh"
td03_owned volume "$TD03_SECRET_VOLUME" || die "volume $TD03_SECRET_VOLUME missing; run scripts/td03-prepare.sh"
for container in "$TD03_DB_CONTAINER" "$TD03_API_CONTAINER"; do
  if td03_owned container "$container"; then
    die "container $container already exists; run scripts/td03-down.sh to replace it"
  fi
done
schema_file="$(host_path "$APP_ROOT/db/init/001-schema.sql")"

# --- PostgreSQL --------------------------------------------------------------
# Network alias "postgres" keeps DATABASE_HOST=postgres valid even if the
# container name is overridden for a disposable replay.
note "starting $TD03_DB_CONTAINER from $POSTGRES_IMAGE"
docker run --detach \
  --name "$TD03_DB_CONTAINER" \
  --hostname postgres \
  --network "$TD03_NETWORK" --network-alias postgres \
  "${TD03_LABELS[@]}" \
  --restart no \
  --memory 512m --cpus 1.0 --pids-limit 200 \
  --stop-timeout 30 \
  --env "POSTGRES_DB=$TD03_POSTGRES_DB" \
  --env "POSTGRES_USER=$TD03_POSTGRES_USER" \
  --env "POSTGRES_PASSWORD_FILE=$TD03_SECRET_PATH" \
  --mount "type=volume,source=$TD03_DATA_VOLUME,target=/var/lib/postgresql/data" \
  --mount "type=volume,source=$TD03_SECRET_VOLUME,target=/run/secrets,readonly" \
  --mount "type=bind,source=$schema_file,target=/docker-entrypoint-initdb.d/001-schema.sql,readonly" \
  --health-cmd "pg_isready -h 127.0.0.1 -U $TD03_POSTGRES_USER -d $TD03_POSTGRES_DB" \
  --health-interval 5s --health-timeout 3s --health-retries 5 --health-start-period 20s \
  "$POSTGRES_IMAGE" >/dev/null

# Wait for readiness over TCP (127.0.0.1), not the init-time Unix socket, and
# for the course schema to exist.
for attempt in $(seq 1 60); do
  if docker exec "$TD03_DB_CONTAINER" pg_isready -q -h 127.0.0.1 \
       -U "$TD03_POSTGRES_USER" -d "$TD03_POSTGRES_DB" 2>/dev/null \
     && [[ "$(td03_psql -c "SELECT to_regclass('public.items') IS NOT NULL" 2>/dev/null)" == t ]]; then
    note "PostgreSQL ready after ${attempt}s"
    break
  fi
  [[ "$attempt" -lt 60 ]] || { docker logs --tail 30 "$TD03_DB_CONTAINER" >&2; die "PostgreSQL not ready after 60s"; }
  sleep 1
done

# --- API ---------------------------------------------------------------------
note "starting $TD03_API_CONTAINER from $DELIVERY_API_IMAGE"
docker run --detach \
  --name "$TD03_API_CONTAINER" \
  --hostname delivery-api \
  --network "$TD03_NETWORK" --network-alias delivery-api \
  "${TD03_LABELS[@]}" \
  --restart no \
  --group-add "$TD03_SECRET_GID" \
  --memory 256m --cpus 0.5 --pids-limit 100 \
  --stop-timeout 30 \
  --env "APP_ENVIRONMENT=$COURSE_ENVIRONMENT_LABEL" \
  --env DATABASE_HOST=postgres \
  --env "DATABASE_PORT=$COURSE_DATABASE_PRIVATE_PORT" \
  --env "POSTGRES_DB=$TD03_POSTGRES_DB" \
  --env "POSTGRES_USER=$TD03_POSTGRES_USER" \
  --env "POSTGRES_PASSWORD_FILE=$TD03_SECRET_PATH" \
  --mount "type=volume,source=$TD03_SECRET_VOLUME,target=/run/secrets,readonly" \
  "$DELIVERY_API_IMAGE" >/dev/null

for attempt in $(seq 1 30); do
  if td03_peer_curl --fail "http://delivery-api:$COURSE_API_PRIVATE_PORT/readyz" >/dev/null 2>&1; then
    note "API ready (peer request to /readyz) after ~${attempt} attempt(s)"
    break
  fi
  [[ "$attempt" -lt 30 ]] || { docker logs --tail 30 "$TD03_API_CONTAINER" >&2; die "API /readyz did not succeed"; }
  sleep 1
done

# --- Summary: identities and absent host bindings ----------------------------
for container in "$TD03_DB_CONTAINER" "$TD03_API_CONTAINER"; do
  docker inspect --format \
    '{{.Name}} id={{.Id}} image={{.Config.Image}} bindings={{json .HostConfig.PortBindings}} published={{json .NetworkSettings.Ports}}' \
    "$container"
done
note "both services running privately on $TD03_NETWORK"
