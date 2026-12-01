# DockerProject: Docker Delivery Pack (ESILV DevOps Foundations 2026-2027)

The supplied Flask/Gunicorn API, PostgreSQL and an unprivileged Nginx proxy, delivered as a
traceable, least-privilege, recoverable system on Docker Desktop (Windows, Git Bash).

```
browser ─127.0.0.1:8080─▶ proxy ──edge──▶ delivery-api ──data (internal)──▶ postgres
                                           (ghcr digest, UID 10001)          (UID 70, named volume)
```

| Lab | What it adds | Runbook |
|---|---|---|
| TD01 | one pinned container on loopback (`scripts/td01-run.sh`) | `docs/TD01-TD02-RUNBOOK.md` |
| TD02 | multi-stage non-root image, OCI labels, GHCR digest in `release.env` | `docs/TD01-TD02-RUNBOOK.md` |
| TD03 | private network, file secret, named volume, checked backup + restore | `docs/TD03-RUNBOOK.md` |
| TD04 | Compose stack, regression, runtime contract, diagnosed incident | `docs/TD04-RUNBOOK.md` |
| TD05 | cap_drop ALL, no-new-privileges, read-only roots, SBOM/scan, leak check | `docs/TD05-RUNBOOK.md` |
| TD06 | CI build-once/scan/release artifact, digest-only deploy, rollback | `docs/TD06-RUNBOOK.md` |
| Final | `scripts/assemble_final_pack.sh` → `final-docker-delivery-pack/` | `docs/templates/` |
| Defense | fault bank → diagnosis → recovery | `docs/DEFENSE-PREP.md` |

Everyday commands:
```bash
. scripts/course-env.sh; set -a; . ./release.env; set +a; export MSYS_NO_PATHCONV=1
docker compose -p docker-delivery up --detach --no-build --wait   # start
bash scripts/smoke.sh && bash scripts/regression.sh               # behave + persist + identity
bash scripts/verify_runtime_contract.sh                            # exposure + hardening
bash scripts/backup.sh backups/$(date -u +%Y%m%dT%H%M%SZ).dump && bash scripts/restore.sh <that file>
```
Never: `docker compose down -v` on purpose, `docker system prune`, printing the secret,
committing `secrets/`, `backups/`, `.env`. App tests: `python -m pytest -q`.
