# Claims index: Docker Delivery Pack

One row per claim. **Definition** and **Test** are pre-filled pointers to versioned files.
**Evidence**, **Result** and **Limitation** must come from *your* runs: replace every `TBD`
with the actual file (+ its line in `MANIFEST.sha256`), PASS / FAIL / BLOCKED, and the limit you
observed. A claim without its own evidence stays `BLOCKED`.

Source commit: see `definitions/SOURCE_COMMIT`. Active image: `definitions/release.env` /
`evidence/TD06/rolled-back-release.txt`.

| ID | Claim | Definition (versioned) | Test (replayable) | Primary evidence (+ sha256 in MANIFEST) | Result | Recovery / rollback | Limitation |
|---|---|---|---|---|---|---|---|
| C01 | Clean build from the declared commit, non-root multi-stage image | `definitions/Dockerfile`, `.dockerignore` | `docker build` with `GIT_SHA=$(git rev-parse HEAD)` (runbooks/TD01-TD02-RUNBOOK.md) | `evidence/TD02/build-first.txt`, `build-second.txt`, `image-inspect.txt` | TBD | rebuild from commit | TBD |
| C02 | Image identity = registry digest + OCI labels; `/version` reports the same SHA | `Dockerfile` (labels + ENV), `release.env` | `docker image inspect`, `curl /version`, `scripts/smoke.sh` with `EXPECTED_GIT_SHA` | `evidence/TD02/repo-digests.txt`, `pull-digest.txt`, `digest-http-version.txt` | TBD | n/a | TBD |
| C03 | Only the proxy is reachable, on 127.0.0.1:8080 | `compose.yaml` (ports, networks) | `scripts/verify_runtime_contract.sh`, `scripts/regression.sh` §3 | `evidence/TD04/proxy-port.txt`, `evidence/TD05/runtime-contract.txt` | TBD | n/a | TBD |
| C04 | Liveness is process-only; readiness fails when PostgreSQL is unavailable | `app/__init__.py` (/healthz, /readyz), `compose.yaml` healthcheck | stop postgres → `/healthz` 200, `/readyz` 503 | `evidence/TD02/http-readyz.txt` (no DB), TBD (stack with DB stopped) | TBD | `docker compose start postgres` | TBD |
| C05 | A written record survives API container recreation | `compose.yaml` (external volume) | `scripts/regression.sh` §5 | `evidence/TD03/03-before.txt`, `03-after.txt`, `evidence/TD04/*regression*.txt` | TBD | n/a | TBD |
| C06 | Backup restores a record removed after the backup | `scripts/backup.sh`, `scripts/restore.sh` | runbooks/TD03-RUNBOOK.md §4 | `evidence/TD03/04-backup.txt`, `04-loss-after-backup.txt`, `04-restore.txt` | TBD | restore into separate target, checksum | covers only data at dump time |
| C07 | Non-root, read-only, no-capability controls are active; a forbidden write is denied | `compose.yaml` `x-hardening`, `user:` | TD05 step 4, `verify_runtime_contract.sh` | `evidence/TD05/runtime-controls.txt`, `root-write-denied.txt`, `api-identity.txt` | TBD | known-good replay (TD05 §5) | daemon-level authority remains (rootful Docker) |
| C08 | The password never appears in images, YAML, env or evidence | `scripts/td03-prepare.sh`, `compose.yaml` (`*_FILE`) | `scripts/td05-leak-check.sh`, `check_definitions.py` | `evidence/TD05/secret-leak-check.txt` | TBD | regenerate secret | host copy chmod not enforced on NTFS |
| C09 | Vulnerability findings are triaged, not hidden | `scripts/td05-scan.sh`, workflow `supply-chain` | `sha256sum -c scanner-artifacts.sha256` | `security/sbom.cdx.json`, `security/TRIAGE.md`, `evidence/TD05/vulnerabilities.json` | TBD | rebuild on approved base | TBD |
| C10 | CI produces the immutable release (one source SHA → one digest, SBOM, scan) | `definitions/.github/workflows/container-delivery.yml` | TD06 step 3 (`gh run view`, checksums) | `evidence/TD06/ci-run.json`, `evidence/TD06/ci/*`, `candidate.txt` | TBD | n/a | TBD |
| C11 | A deliberately unhealthy release is detected and rolled back to P | `scripts/deploy.sh`, `scripts/rollback.sh`, `scripts/regression.sh` | TD06 step 5 | `evidence/TD06/regression-before-rollback.txt` (exit≠0), `rollback.txt`, `regression-after-rollback.txt`, `rolled-back-release.txt` | TBD | `scripts/rollback.sh` | app rollback does not rewind DB data |
| C12 | A diagnosed proxy incident was repaired by the smallest change | `nginx/nginx.conf`, `evidence/TD04/known-good-sha.txt` | TD04 steps 3-4 | `evidence/TD04/incident-*.txt`, `proxy-diff.txt`, `repaired-*.txt` | TBD | recreate proxy only | TBD |
| C13 | Unsafe definitions are rejected by our CI gate | `scripts/check_definitions.py`, `tests/test_definitions_policy.py` | `python -m pytest -q` (in CI `validate`) | TBD (CI run log URL) | TBD | n/a | our gate ≠ instructor validator |

## Contribution and AI disclosure
| Person | Contribution | AI assistance (what, where, how verified) |
|---|---|---|
| TBD | TBD | TBD |
