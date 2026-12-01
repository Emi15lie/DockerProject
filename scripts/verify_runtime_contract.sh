#!/usr/bin/env bash
# Inspect the running stack against the runtime contract; non-zero on any
# violation. Reports every violation, not just the first.
#
#   private API/database, loopback-only proxy, isolated networks, read-only
#   file secret, bounded resources, no dangerous host access, and (TD05)
#   non-root / read-only root / no capabilities / no-new-privileges.
#
# Before TD05 hardening the hardening checks are expected to FAIL; use
# CONTRACT_LEVEL=td04 to check only the TD04 part.
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

level="${CONTRACT_LEVEL:-td05}"
failures=0
check() {  # check "description" command...
  local description="$1"; shift
  if "$@"; then pass "$description"; else printf 'FAIL: %s\n' "$description" >&2; failures=$((failures + 1)); fi
}
field() { docker inspect --format "$2" "$1"; }

declare -A id
for service in proxy delivery-api postgres; do
  id[$service]="$(service_id "$service")"
  [[ -n "${id[$service]}" ]] || die "$service is not running"
done
project="$(field "${id[proxy]}" '{{ index .Config.Labels "com.docker.compose.project" }}')"
edge="${project}_edge"; data="${project}_data"

# --- Exposure ----------------------------------------------------------------
no_ports() { [[ "$(field "$1" '{{json .HostConfig.PortBindings}}')" =~ ^(\{\}|null)$ ]]; }
proxy_loopback_only() {
  local ips ip
  ips="$(field "${id[proxy]}" '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}} {{end}}{{end}}')"
  [[ -n "${ips// /}" ]] || return 1
  for ip in $ips; do [[ "$ip" == 127.0.0.1 ]] || return 1; done
}
check "API has no host port" no_ports "${id[delivery-api]}"
check "PostgreSQL has no host port" no_ports "${id[postgres]}"
check "proxy published on 127.0.0.1 only" proxy_loopback_only

# --- Networks ----------------------------------------------------------------
networks_of() { field "$1" '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//'; }
check "proxy only on $edge" test "$(networks_of "${id[proxy]}")" = "$edge"
check "API on $data + $edge" test "$(networks_of "${id[delivery-api]}")" = "$(printf '%s\n' "$data" "$edge" | sort | tr '\n' ' ' | sed 's/ $//')"
check "PostgreSQL only on $data" test "$(networks_of "${id[postgres]}")" = "$data"
check "$data is internal (no outside route)" test "$(docker network inspect --format '{{.Internal}}' "$data")" = true

# --- Secret ------------------------------------------------------------------
secret_ro() { [[ "$(field "$1" '{{range .Mounts}}{{if eq .Destination "/run/secrets"}}{{.RW}}{{end}}{{end}}')" == false ]]; }
no_secret_in_env() { ! field "$1" '{{json .Config.Env}}' | grep -q 'POSTGRES_PASSWORD='; }
for service in delivery-api postgres; do
  check "$service mounts /run/secrets read-only" secret_ro "${id[$service]}"
  check "$service has no password value in its environment" no_secret_in_env "${id[$service]}"
done
check "API can read the secret file" docker exec "${id[delivery-api]}" test -r /run/secrets/postgres_password.txt

# --- Resources and dangerous host access -------------------------------------
no_dangerous_mount() { ! field "$1" '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' | grep -Eq '(docker\.sock$|^/$)'; }
for service in proxy delivery-api postgres; do
  c="${id[$service]}"
  check "$service memory limit set" test "$(field "$c" '{{.HostConfig.Memory}}')" -gt 0
  check "$service CPU limit set" test "$(field "$c" '{{.HostConfig.NanoCpus}}')" -gt 0
  check "$service pids limit set" test "$(field "$c" '{{if .HostConfig.PidsLimit}}{{.HostConfig.PidsLimit}}{{else}}0{{end}}')" -gt 0
  check "$service not privileged" test "$(field "$c" '{{.HostConfig.Privileged}}')" = false
  check "$service not in host network/PID namespace" test "$(field "$c" '{{.HostConfig.NetworkMode}}|{{.HostConfig.PidMode}}')" = "$(field "$c" '{{.HostConfig.NetworkMode}}')|"
  check "$service has no docker.sock or host-root mount" no_dangerous_mount "$c"
done
check "no service uses host networking" bash -c "! docker inspect --format '{{.HostConfig.NetworkMode}}' ${id[*]} | grep -qx host"

# --- TD05 hardening ----------------------------------------------------------
if [[ "$level" == td05 ]]; then
  for service in proxy delivery-api postgres; do
    c="${id[$service]}"
    check "$service: capabilities ALL dropped" bash -c "docker inspect --format '{{json .HostConfig.CapDrop}}' '$c' | grep -q '\"ALL\"'"
    check "$service: no-new-privileges" bash -c "docker inspect --format '{{json .HostConfig.SecurityOpt}}' '$c' | grep -q 'no-new-privileges'"
    check "$service: read-only root filesystem" test "$(field "$c" '{{.HostConfig.ReadonlyRootfs}}')" = true
    check "$service: main process non-root" test "$(docker exec "$c" id -u)" != 0
  done
  check "API runs as UID 10001" test "$(docker exec "${id[delivery-api]}" id -u)" = 10001
  check "API effective capabilities are empty" docker exec "${id[delivery-api]}" grep -q '^CapEff:[[:space:]]*0000000000000000' /proc/1/status
  check "API NoNewPrivs=1" docker exec "${id[delivery-api]}" grep -q '^NoNewPrivs:[[:space:]]*1' /proc/1/status
fi

if ((failures > 0)); then
  echo "FAIL: runtime contract ($level): $failures violation(s)" >&2
  exit 1
fi
echo "PASS: runtime contract ($level)"
