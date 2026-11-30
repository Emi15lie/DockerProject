# TD04 runbook: one Compose stack, one diagnosed incident

Prerequisite: TD03 done (`postgres`/`delivery-api` containers, `td03-private`, the two
volumes, `release.env` with the GHCR digest, marker item `td03-api-marker`).
Git Bash, repo root, Docker Desktop running.

```bash
. scripts/course-env.sh
set -a; . ./release.env; set +a          # DELIVERY_API_IMAGE for Compose interpolation
export MSYS_NO_PATHCONV=1                # Git Bash: keep /run/... paths intact for docker
mkdir -p evidence/TD04
```

## 1. Adopt the TD03 runtime (remove containers + network, KEEP volumes)
```bash
docker volume ls | tee evidence/TD04/volumes-before.txt
docker inspect delivery-api postgres --format '{{.Name}} {{json .Config.Labels}}' | tee evidence/TD04/td03-labels.txt
docker network inspect td03-private --format '{{json .Labels}}' | tee -a evidence/TD04/td03-labels.txt
# Labels must say course.lab=TD03 / course.environment=course-lab. Otherwise STOP.
bash scripts/td03-down.sh | tee evidence/TD04/td03-down.txt         # containers only
docker network rm td03-private
docker volume ls | tee evidence/TD04/volumes-after-adopt.txt        # both volumes still there
docker compose -p docker-delivery config --quiet && echo "config OK"
docker compose -p docker-delivery config > evidence/TD04/resolved-compose.yaml
```
Read `resolved-compose.yaml`: three services, one `published: "8080"` with
`host_ip: 127.0.0.1`, the two volumes marked `external: true`.

## 2. Start and record known-good
```bash
git rev-parse HEAD | tee evidence/TD04/known-good-sha.txt     # the commit that contains this compose.yaml
docker compose -p docker-delivery up --detach --no-build --wait --wait-timeout 120
docker compose -p docker-delivery ps | tee evidence/TD04/ps-healthy.txt
for p in healthz readyz version; do curl --fail --silent --show-error "http://127.0.0.1:8080/$p"; echo; done | tee evidence/TD04/baseline-http.txt
docker inspect --format '{{.Config.Image}}' "$(docker compose -p docker-delivery ps -q delivery-api)" | tee evidence/TD04/api-image.txt
curl -s http://127.0.0.1:8080/api/items | tee evidence/TD04/items-td03-marker.json   # td03-api-marker still there
docker compose -p docker-delivery logs --no-color --tail 40 proxy delivery-api > evidence/TD04/baseline-logs.txt 2>&1
bash scripts/smoke.sh | tee evidence/TD04/baseline-smoke.txt
bash scripts/regression.sh | tee evidence/TD04/baseline-regression.txt
CONTRACT_LEVEL=td04 bash scripts/verify_runtime_contract.sh | tee evidence/TD04/contract-td04.txt
```
`known-good-sha.txt` is what TD05 replays. If you change `compose.yaml`/`nginx.conf`
during TD04, commit first and record the new SHA.

## 3. Incident (the *other* teammate injects it, keeps the cause private)
The injector edits **only** `nginx/nginx.conf`, one reversible proxy→API change
(not ports, credentials or data). The diagnoser then runs, **before touching anything**:
```bash
docker compose -p docker-delivery up --detach --no-build --no-deps --force-recreate proxy
date -u +%FT%TZ | tee evidence/TD04/incident-start.txt
curl --silent --max-time 5 --output evidence/TD04/incident-body.txt --write-out '%{http_code}\n' \
  http://127.0.0.1:8080/healthz | tee evidence/TD04/incident-status.txt
docker compose -p docker-delivery ps --all | tee evidence/TD04/incident-ps.txt
docker compose -p docker-delivery logs --no-color --tail 80 proxy > evidence/TD04/incident-proxy-logs.txt 2>&1
docker compose -p docker-delivery logs --no-color --tail 40 delivery-api > evidence/TD04/incident-api-logs.txt 2>&1
# Is the API itself fine? (bypass the proxy, from inside the edge network)
docker run --rm --network docker-delivery_edge "$CURL_IMAGE" -sS -i --max-time 5 http://delivery-api:8000/readyz \
  | tee evidence/TD04/incident-api-direct.txt
docker compose -p docker-delivery exec postgres pg_isready -h 127.0.0.1 -U delivery -d delivery \
  | tee evidence/TD04/incident-db-ready.txt
git diff -- nginx/nginx.conf | tee evidence/TD04/proxy-diff.txt
```
Reading guide: proxy 502/504 + API direct 200 + DB ready ⇒ the fault is the proxy→API hop
(upstream name/port, resolver, network). Proxy log lines such as `connect() failed`,
`could not be resolved`, or `upstream timed out` name the broken part.

## 4. Smallest repair, replay
Edit the single broken line (or `git checkout -- nginx/nginx.conf` if you can justify it
line by line), then recreate **only** the proxy:
```bash
docker compose -p docker-delivery config --quiet
docker compose -p docker-delivery up --detach --no-build --no-deps --force-recreate --wait --wait-timeout 120 proxy
curl --silent --show-error --max-time 5 --output evidence/TD04/repaired-body.json --write-out '%{http_code}\n' \
  http://127.0.0.1:8080/healthz | tee evidence/TD04/repaired-status.txt
curl --fail --silent --show-error http://127.0.0.1:8080/readyz  | tee evidence/TD04/repaired-ready.json
curl --fail --silent --show-error http://127.0.0.1:8080/version | tee evidence/TD04/repaired-version.json
docker compose -p docker-delivery port proxy 8080 | tee evidence/TD04/proxy-port.txt
bash scripts/smoke.sh | tee evidence/TD04/repaired-smoke.txt
bash scripts/regression.sh | tee evidence/TD04/repaired-regression.txt
```

## 5. OBSERVATIONS.md (your words)
First UTC observation, known-good SHA, API digest, failed request + status, internal API
and DB results, ≥2 hypotheses, the one supported by evidence, the line you changed,
the request after repair, and what was **not** tested.
```bash
docker compose -p docker-delivery ps | tee evidence/TD04/ps-final.txt
git diff --check && test -s evidence/TD04/OBSERVATIONS.md
```

## Design notes to be able to explain
- **edge / data networks**: proxy can't reach PostgreSQL at all; `data` is `internal`
  (no outside route). Only the API sits on both.
- **API health = readiness** (`/readyz`), so `depends_on: service_healthy` keeps the proxy
  from receiving traffic before the DB answers; `/healthz` stays process-only liveness.
- **nginx `resolver 127.0.0.11` + variable `proxy_pass`**: re-resolves `delivery-api`, so a
  recreated API (new IP) is reached without restarting the proxy (regression proves it).
- **external volumes**: Compose can neither create nor delete them; `down -v` is harmless to data.
- `backup.sh`/`restore.sh` now find the Compose `postgres` container automatically.
