#!/usr/bin/env bash
# Stop and remove ONLY the two labelled TD03 service containers.
# Volumes (data, secret) and the network are deliberately kept.
set -Eeuo pipefail
. "$(dirname -- "$0")/td03-common.sh"

for container in "$TD03_API_CONTAINER" "$TD03_DB_CONTAINER"; do
  if td03_owned container "$container"; then
    lab="$(docker inspect --format '{{ index .Config.Labels "course.lab" }}' "$container")"
    [[ "$lab" == TD03 ]] || die "container $container is labelled course.lab=$lab, not TD03; leaving it"
    note "stopping and removing $container ($(docker inspect --format '{{.Id}}' "$container"))"
    docker stop --time 30 "$container" >/dev/null
    docker rm "$container" >/dev/null
  else
    note "$container not present"
  fi
done
note "kept volumes $TD03_DATA_VOLUME, $TD03_SECRET_VOLUME and network $TD03_NETWORK"
