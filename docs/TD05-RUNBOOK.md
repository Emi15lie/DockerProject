# TD05 runbook: same stack, less authority, reviewed supply chain

Prerequisite: TD04 stack running from the **TD04 known-good commit**, smoke + regression PASS.
Then check out the TD05 commit (hardened `compose.yaml`). Git Bash, repo root.

```bash
. scripts/course-env.sh
set -a; . ./release.env; set +a
export MSYS_NO_PATHCONV=1
mkdir -p evidence/TD05
```

## 1. Exact artifact + baseline
```bash
printf 'captured_at_utc=%s\nimage=%s\n' "$(date -u +%FT%TZ)" "$DELIVERY_API_IMAGE" > evidence/TD05/image-under-review.txt
docker compose -p docker-delivery ps | tee evidence/TD05/before-ps.txt
bash scripts/smoke.sh | tee evidence/TD05/before-smoke.txt
bash scripts/regression.sh | tee evidence/TD05/before-regression.txt
```
Write `evidence/TD05/THREAT_MODEL.md` (six assets: Docker daemon, database network,
password file, API/proxy filesystem, image identity, one runtime dependency, e.g. psycopg
or OpenSSL). Per asset: attacker path → abuse → control → test that could disprove it.

## 2. SBOM + scan of the exact digest (no Docker socket)
The lab's command block does not work as-is in Git Bash (bind-mount paths), so use:
```bash
bash scripts/td05-scan.sh | tee evidence/TD05/scan-run.txt
```
It refuses to scan if the running API differs from `release.env`, exports the image to a tar,
runs pinned Trivy on the tar read-only, writes `sbom.cdx.json`, `vulnerabilities.json`,
`scanned-digest.txt`, `scanner-stderr.txt` (DB download/update status: quote it) and
`scanner-artifacts.sha256`, and prints severity counts. Record what **you** observe.

## 3. Apply the hardening and test the permitted path
The TD05 commit adds to every service (`x-hardening` in `compose.yaml`):
`cap_drop: [ALL]`, `no-new-privileges`, `read_only: true`, explicit non-root `user`,
small `tmpfs` for the only writable paths. PostgreSQL runs directly as UID 70 (no root
entrypoint step → no capability to add back); its **documented exception** is the writable
data volume (+ tmpfs socket dir).
```bash
docker compose -p docker-delivery config --quiet
docker compose -p docker-delivery up --detach --no-build --force-recreate --wait --wait-timeout 120
bash scripts/smoke.sh | tee evidence/TD05/smoke-hardened.txt
bash scripts/regression.sh | tee evidence/TD05/regression-hardened.txt
docker compose -p docker-delivery ps | tee evidence/TD05/hardened-ps.txt
bash scripts/verify_runtime_contract.sh | tee evidence/TD05/runtime-contract.txt
```

## 4. Forbidden action fails for the intended reason
Run the lab's step-4 block as published **except** the final `docker run ... python -c`
leak check, which needs Windows paths; use instead:
```bash
bash scripts/td05-leak-check.sh | tee evidence/TD05/secret-leak-check.txt
```
Expected: `touch: cannot touch '/app/td05-denied': Read-only file system`, `exit_code=1`
(root, yet denied by the read-only mount, not by file ownership); `CapEff: 0000000000000000`
and `NoNewPrivs: 1` for API and proxy; PostgreSQL processes owned by `70`.

## 5. Triage + definition replay
`evidence/TD05/TRIAGE.md`: for each HIGH/CRITICAL in **your** scan. In our replay the
fixable ones were all Debian packages of the frozen `python:3.12-slim` base (openssl/libssl3,
zlib1g, libzstd1, libpcre2, apt). Questions to answer per finding: is it reachable on the
API request path (the API makes no outbound TLS; psycopg ships its own libpq), fix available,
disposition (rebuild on an instructor-approved newer base / mitigate / time-bounded accept),
owner, review date, residual risk. Swapping the base digest needs instructor approval.

Known-good replay. Under Git Bash, give `docker compose -f` a Windows path:
```bash
known_good_sha="$(cat evidence/TD04/known-good-sha.txt)"
rollback_dir="$(mktemp -d)"; rmdir "$rollback_dir"
git worktree add --detach "$rollback_dir" "$known_good_sha"
kg_compose="$(cygpath -m "$rollback_dir/compose.yaml")"
docker compose -p docker-delivery -f "$kg_compose" config --quiet
docker compose -p docker-delivery -f "$kg_compose" up --detach --no-build --force-recreate --wait --wait-timeout 120
bash scripts/smoke.sh | tee evidence/TD05/known-good-smoke.txt
docker compose -p docker-delivery up --detach --no-build --force-recreate --wait --wait-timeout 120
bash scripts/smoke.sh | tee evidence/TD05/returned-hardened-smoke.txt
bash scripts/regression.sh | tee evidence/TD05/returned-hardened-regression.txt
git worktree remove "$rollback_dir"
```
Then the lab's live checkpoint block (replace `python3` by `python` if `python3` is the
Microsoft Store stub on your PC), and `evidence/TD05/OBSERVATIONS.md` in your words.
