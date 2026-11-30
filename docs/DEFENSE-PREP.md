# Defense prep: the 10 published faults

8-10 min each: claim trace (2) → **symptom → hypothesis → one discriminating test → then
change** (3) → safe recovery + verification (2) → limitation + own contribution + AI use (1-3).
Always: confirm the Docker context first (`docker context show`), save the symptom before
changing anything, never `down -v` / delete volumes / print the secret.

Setup for every command below:
```bash
. scripts/course-env.sh; set -a; . ./release.env; set +a; export MSYS_NO_PATHCONV=1
p="docker compose -p docker-delivery"
```

| Fault (bank) | First observation | Discriminating test | Smallest safe fix → verify |
|---|---|---|---|
| Wrong host port / port collision | `curl 127.0.0.1:8080` refused; `$p ps` proxy not running or `Error ... port is already allocated` | `$p port proxy 8080`; `docker ps --format '{{.Names}} {{.Ports}}'` (who owns 8080?) | fix `ports:` / stop only the foreign owner after checking its labels → `$p up -d --no-deps proxy`, smoke |
| API → non-existent DB hostname | proxy 200 on `/healthz`, 503 on `/readyz`; API `unhealthy` | `$p logs --tail 30 delivery-api` (`readiness_failed`); `$p exec delivery-api env \| grep DATABASE_HOST`; DB `pg_isready` OK | restore `DATABASE_HOST: postgres` → recreate API only, `/readyz` 200 |
| PostgreSQL running but not ready | same 503 + API unhealthy | `$p exec postgres pg_isready -h 127.0.0.1 -U delivery -d delivery`; `$p logs postgres` | wait / fix DB cause; never wipe data; API recovers by itself (`depends_on restart: true`) |
| Secret file missing / unusable permissions | API container exits or 503; log `POSTGRES_PASSWORD_FILE does not reference a regular file` / Permission denied | `$p exec delivery-api id` (has group 20001?); `docker run --rm --network none -v docker-delivery_course-secret:/s:ro --entrypoint ls "$POSTGRES_IMAGE" -ln /s` (owner 70, group 20001, 0440) | `bash scripts/bootstrap.sh` (re-applies owner/mode, keeps value) or restore `group_add` → recreate |
| API write under read_only | 500 / log `Read-only file system` | `docker inspect -f '{{.HostConfig.ReadonlyRootfs}}'`; which path? only `/tmp` is tmpfs | don't disable read_only: add a narrow tmpfs for that path if justified → contract check |
| Health OK, readiness path misconfigured | container `unhealthy` but `/healthz` 200 | `docker inspect -f '{{json .State.Health}}'` shows the probe URL/exit; compare with `/readyz` route | fix the healthcheck `test` → recreate service, `$p ps` healthy |
| New image healthy but wrong Git SHA | `/version.git_sha` ≠ expected | `docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' <digest>` vs `/version` | this is a release identity failure → `scripts/rollback.sh` (or deploy.sh auto-recovers) |
| New image fails smoke → rollback | `deploy.sh` exits 1 / smoke FAIL | `cat deploy/state/*`, `history.log`; running digest | `scripts/rollback.sh` → regression PASS, `current-image` = P |
| Named volume absent from a Compose change | data "gone", new empty DB | `$p config` (volumes section), `docker volume ls`, `docker inspect ... .Mounts` | restore the volume mapping (`external: true` name) → recreate postgres; TD03 marker back; **no restore needed** if volume intact |
| Proxy healthy but wrong host interface | works on 127.0.0.1? check `docker port` shows `0.0.0.0` | `$p port proxy 8080`; `verify_runtime_contract.sh` FAIL line | put back `127.0.0.1:` → recreate proxy, contract PASS |

Six questions to rehearse (from the project page): source SHA vs image ID vs tag vs digest;
whose localhost at each hop (browser→host loopback, proxy→`delivery-api` DNS, API→`postgres`
DNS, healthcheck→container's own 127.0.0.1); who owns persistent state and how restore was
proven; which observation isolated the Compose fault; which control denies a forbidden
action and what risk remains (rootful daemon, frozen base CVEs); what runs now and what P is.
