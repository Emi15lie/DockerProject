# TD06 runbook: forward by digest, back by proof

Follow the lab's TD06 steps; this page lists what our scripts do and the Windows
adjustments. Prerequisite: TD05 stack healthy, running `release.env`'s GHCR digest (= **P**).

```bash
. scripts/course-env.sh
set -a; . ./release.env; set +a
export MSYS_NO_PATHCONV=1
mkdir -p evidence/TD06
```
Where the lab writes `python3`, use `python` if `python3` is the Microsoft Store stub.

## What the scripts guarantee
| Script | Contract |
|---|---|
| `deploy.sh --initialize P` | one-time: records the **running, verified** P in `deploy/state/current-image` |
| `deploy.sh D` | accepts only `ghcr.io/...@sha256:<64 hex>` (a tag exits 1, nothing changes); refuses if a `pending-operation` marker exists; **pulls, never builds**; checks D's full OCI revision; recreates **only** `delivery-api`; verifies running digest = D, `/version.git_sha` = D's revision, smoke, loopback-only publication. Success: previous=P, current=D. Failure: recreates P, verifies it, records `last-failed-image`, exits 1. If recovery also fails: exit 3, marker kept with `status=recovery-failed` |
| `rollback.sh` | needs current+previous digests and no pending marker; pulls P, activates it, checks `/version` = P's revision, runs smoke **and** regression, then swaps current/previous. Never touches the database |
| `regression.sh` | fails on any identity mismatch (`EXPECTED_GIT_SHA`, running digest), exposure, missing TD03 marker, or lost item after API recreation |

State lives in `deploy/state/` (gitignored) with `history.log`. Both scripts were replayed
end to end (initialize → deploy D → failing regression with P's SHA → rollback → P active,
plus a deliberately bad candidate auto-recovered) on a local test registry.

## CI (step 2)
- The workflow publishes only on a push to branch **`coursework`** (path-filtered; docs
  and evidence do not publish). PRs only validate.
- `validate`: pytest (incl. `tests/test_definitions_policy.py`, which proves the gate
  **rejects** a public DB, a wildcard bind, docker.sock, root, a missing read-only root…),
  `bash -n` + shellcheck, pinned hadolint, `compose config`, `check_definitions.py`, credential scan.
- `publish` (only job with `packages: write`): build once, tag `:<full SHA>`, push.
- `supply-chain` (`packages: read`): pull the exact digest, check its OCI revision = commit,
  SBOM + filtered HIGH/CRITICAL scan from an exported tar, policy (fixable CRITICAL blocks;
  fixable HIGH → `decision=REVIEW` for the approver), artifact **`release`** with
  `release.env` (`image=`, `git_sha=`, `run_url=`), `sbom.cdx.json`, `vulnerabilities.json`,
  `scan-policy.txt`, `artifact-checksums.sha256`. That's exactly what the lab's step 3 downloads.

```bash
git switch -c coursework          # or push the reviewed branch to coursework
git push origin coursework
```
GHCR permission: the package `delivery-api` was first pushed by a person (TD02). Before
CI can push to it, open GitHub → your profile → Packages → `delivery-api` → Package
settings → **Manage Actions access** → add `Emi15lie/DockerProject` with **Write**.
(The image's `org.opencontainers.image.source` label also links it to the repo.)
If CI cannot push, record BLOCKED with the run URL; do not fabricate D.

## Steps 3-5
Use the lab commands. Notes:
- `gh` is installed (`gh auth login` once, in your own terminal).
- APPROVAL.md must be written by the teammate who is **not** deploying, with the real
  `decision=` and a `scan_disposition=` that answers `scan-policy.txt`.
- The GHCR read login block in step 4 works as is in Git Bash (`npipe` engine is fine there).
- After the rollback, P (TD02/TD05 digest) is active again: that is the final state the
  pack describes.
