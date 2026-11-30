# TD03 runbook: private, persistent, recoverable data

Run everything from the repository root in **Git Bash** (Docker Desktop running).
Every command saves its real output under `evidence/TD03/` (gitignored, packaged
separately for grading). Do not edit outputs by hand; if something fails, keep
the failure and write it down in `OBSERVATIONS.md`.

| Script | What it does | Touches |
|---|---|---|
| `scripts/td03-prepare.sh` | network `td03-private`, volumes `docker-delivery_pgdata` + `docker-delivery_course-secret`, generates the password file | creates only; reuses objects that carry our labels |
| `scripts/td03-run.sh` | starts `postgres` then `delivery-api` on the private network, no `-p` | creates 2 containers |
| `scripts/td03-down.sh` | stops/removes only those 2 TD03-labelled containers | keeps volumes and network |
| `scripts/backup.sh` | `pg_dump -Fc` → `backups/td03.dump` + `.sha256`, checks it | reads working DB |
| `scripts/restore.sh` | checksum → restore into a separate throwaway Postgres (`--network none`) → compare → remove the throwaway | never touches working DB |

## 0. Precondition: the TD02 digest

`td03-run.sh` refuses to start without `release.env` containing
`DELIVERY_API_IMAGE=ghcr.io/<owner>/<repo>/delivery-api@sha256:...`.
Rebuild from the current commit (the Dockerfile changed), push, and record the digest (TD02 step 4).
If GHCR is really blocked, write that as **BLOCKED** in `evidence/TD02/OBSERVATIONS.md`
and run with `TD03_ALLOW_UNPUBLISHED_IMAGE=1 DELIVERY_API_IMAGE=<local tag>`. The
TD03 claim is then limited by the BLOCKED gate.

```bash
. scripts/course-env.sh
mkdir -p evidence/TD03
{ date -u +%FT%TZ; docker version --format 'engine {{.Server.Version}}'; docker compose version; git rev-parse HEAD; cat release.env; } \
  | tee evidence/TD03/00-context.txt
```

## 1. Prepare private resources and the file secret

```bash
bash scripts/td03-prepare.sh 2>&1 | tee evidence/TD03/01-prepare.txt
docker network inspect td03-private --format '{{.Name}} driver={{.Driver}} labels={{json .Labels}}' | tee -a evidence/TD03/01-prepare.txt
docker volume inspect docker-delivery_pgdata docker-delivery_course-secret --format '{{.Name}} labels={{json .Labels}}' | tee -a evidence/TD03/01-prepare.txt
```
Expected in the output: postgres (70) and the API *with* group 20001 **can** read the
secret (only a byte count is printed); the API *without* group 20001 and nobody (65534)
**cannot**. The password never appears. The API container gets `--group-add 20001`.

## 2. Connect PostgreSQL and the API privately

```bash
bash scripts/td03-run.sh 2>&1 | tee evidence/TD03/02-run.txt
for c in postgres delivery-api; do
  docker inspect --format '{{.Name}} PortBindings={{json .HostConfig.PortBindings}}' "$c"
done | tee evidence/TD03/02-port-bindings.txt          # both must be {} / null
docker network inspect td03-private --format '{{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}' \
  | tee evidence/TD03/02-network-members.txt
MSYS_NO_PATHCONV=1 docker run --rm --network td03-private "$CURL_IMAGE" -sS -i http://delivery-api:8000/readyz \
  | tee evidence/TD03/02-readyz-peer.txt               # 200 {"status":"ready"}
MSYS_NO_PATHCONV=1 docker run --rm --network td03-private "$CURL_IMAGE" -sS http://delivery-api:8000/version \
  | tee evidence/TD03/02-version.txt                   # git_sha must equal the image revision
docker inspect delivery-api --format '{{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}}' \
  | tee evidence/TD03/02-limits.txt
```

## 3. Prove data survives container replacement

```bash
. scripts/td03-common.sh
{
  date -u +%FT%TZ
  td03_psql -c "INSERT INTO items(name) VALUES ('td03-sql-marker') RETURNING id, name"
  td03_peer_curl -X POST -H 'Content-Type: application/json' -d '{"name":"td03-api-marker"}' http://delivery-api:8000/api/items; echo
  echo "BEFORE ids:"; docker inspect -f '{{.Name}} {{.Id}}' postgres delivery-api
  td03_psql -c "SELECT id, name, created_at FROM items ORDER BY id"
} 2>&1 | tee evidence/TD03/03-before.txt

bash scripts/td03-down.sh 2>&1 | tee evidence/TD03/03-down.txt
bash scripts/td03-run.sh  2>&1 | tee evidence/TD03/03-rerun.txt

{
  date -u +%FT%TZ
  echo "AFTER ids:"; docker inspect -f '{{.Name}} {{.Id}}' postgres delivery-api
  td03_psql -c "SELECT id, name, created_at FROM items ORDER BY id"
  td03_peer_curl http://delivery-api:8000/api/items; echo
} 2>&1 | tee evidence/TD03/03-after.txt
```
Claim: **different** container IDs + **same** rows ⇒ the data lives in the named
volume, not in the container. (A simple `docker restart` keeps the same ID and proves nothing.)

## 4. Backup and tested restore

```bash
bash scripts/backup.sh 2>&1 | tee evidence/TD03/04-backup.txt
# Optional but strong: delete a marker AFTER the backup, then show the restore brings it back.
td03_psql -c "DELETE FROM items WHERE name='td03-sql-marker' RETURNING id" | tee evidence/TD03/04-loss-after-backup.txt
bash scripts/restore.sh 2>&1 | tee evidence/TD03/04-restore.txt
```
`restore.sh` prints: checksum PASS, empty target, `pg_restore` time in ms, restored rows,
comparison with the working DB, and "working DB unchanged". On any failure it keeps the
dump and the throwaway container and stops; do **not** delete `docker-delivery_pgdata`.

## 5. OBSERVATIONS.md (your own words)

Write `evidence/TD03/OBSERVATIONS.md` with three **separate** claims, each pointing
to the files above (definition → test → output file → PASS/FAIL/BLOCKED → limitation):

1. **Private reachability**: network membership, DNS name `postgres`/`delivery-api`, `/readyz` 200 from a peer, `PortBindings` empty.
2. **Persistence**: same rows after replacing both containers; IDs before/after.
3. **Recovery**: checksum, archive listing, restore into separate volume, matching rows, elapsed ms, working DB untouched.

Limitation to state: the backup recovers only what existed at dump time (later writes
are lost); no schedule, no off-host copy, no RPO/RTO target. On Windows, `chmod 600`
on the host password file is not enforced by NTFS; the authoritative copy is the
0440 file inside the Docker volume.

## Clean exit (keeps data for TD04)

```bash
bash scripts/td03-down.sh     # containers only; never `docker volume prune` / `compose down -v`
```
