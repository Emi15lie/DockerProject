#!/usr/bin/env bash
# TD03 step 1: private network, named data volume, file secret.
# Idempotent: reuses objects only when they carry our course labels.
# Never prints the password.
set -Eeuo pipefail
. "$(dirname -- "$0")/td03-common.sh"

# 1. Private user-defined bridge: gives Docker DNS (postgres -> container IP).
if td03_owned network "$TD03_NETWORK"; then
  note "network $TD03_NETWORK already exists and is ours; reusing"
else
  docker network create --driver bridge "${TD03_LABELS[@]}" "$TD03_NETWORK" >/dev/null
  note "created network $TD03_NETWORK"
fi

# 2. Named volumes: database files, and the Docker-owned password file.
for volume in "$TD03_DATA_VOLUME" "$TD03_SECRET_VOLUME"; do
  if td03_owned volume "$volume"; then
    note "volume $volume already exists and is ours; reusing"
  else
    docker volume create "${TD03_LABELS[@]}" "$volume" >/dev/null
    note "created volume $volume"
  fi
done

# 3. Password: generated once into an ignored host file (mode 0600).
#    On Windows/NTFS chmod is advisory only; the authoritative copy is the
#    volume file below, whose Linux permissions are enforced.
secret_dir="$(dirname -- "$TD03_SECRET_HOST_FILE")"
mkdir -p "$secret_dir" "$APP_ROOT/backups"
chmod 700 "$secret_dir" "$APP_ROOT/backups" 2>/dev/null || true
td03_require_ignored "$TD03_SECRET_HOST_FILE"
if [[ -s "$TD03_SECRET_HOST_FILE" ]]; then
  note "host secret file already present; keeping it (value not shown)"
else
  ( umask 077; openssl rand -hex 32 > "$TD03_SECRET_HOST_FILE" )
  note "generated a 64-hex-character password into $(basename -- "$TD03_SECRET_HOST_FILE")"
fi

# 4. Copy it into the secret volume through stdin (no bind mount, no echo).
#    Owner postgres (70), group 10001 (API), mode 0440: both can read, nobody
#    can write, other users get nothing. Directory 0550 with the same owners.
docker run --rm -i --network none "${TD03_LABELS[@]}" \
  --mount "type=volume,source=$TD03_SECRET_VOLUME,target=/run/secrets" \
  --entrypoint sh "$POSTGRES_IMAGE" -c '
    set -eu
    umask 077
    tr -d "\r\n" > /run/secrets/postgres_password.txt
    chown '"$TD03_POSTGRES_UID:$TD03_API_GID"' /run/secrets /run/secrets/postgres_password.txt
    chmod 0550 /run/secrets
    chmod 0440 /run/secrets/postgres_password.txt
  ' < "$TD03_SECRET_HOST_FILE"
note "secret copied into volume $TD03_SECRET_VOLUME (owner 70, group 10001, mode 0440)"

# 5. Prove readability as each consumer, through a read-only mount, without
#    displaying the value: print only the byte count.
for identity in "$TD03_POSTGRES_UID:$TD03_POSTGRES_UID" "10001:$TD03_API_GID" "65534:65534"; do
  if docker run --rm --network none --user "$identity" "${TD03_LABELS[@]}" \
      --mount "type=volume,source=$TD03_SECRET_VOLUME,target=/run/secrets,readonly" \
      --entrypoint sh "$POSTGRES_IMAGE" -c "wc -c < $TD03_SECRET_PATH" 2>/dev/null; then
    note "uid:gid $identity CAN read the secret (byte count above)"
  else
    note "uid:gid $identity cannot read the secret"
  fi
done
note "expected: 70 and 10001 can read; 65534 (nobody) cannot"
