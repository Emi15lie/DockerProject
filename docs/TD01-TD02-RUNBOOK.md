# TD01 + TD02 replay runbook (Windows, Git Bash, Docker Desktop)

Re-run both labs on this computer so the evidence, image and `release.env` all match
the **current commit** of `review/td02-td03-fixes`. Everything lands in `evidence/`
(gitignored, packaged separately). Never edit an output file by hand; write your
interpretation only in the `OBSERVATIONS.md` files, in your own words.

Start every session with:
```bash
cd /c/Users/comew/Documents/DockerProject
git switch review/td02-td03-fixes
. scripts/course-env.sh
```

Helper used below: run a command, save its output **and its exit status**.
```bash
card() {  # usage: card FILE command...   -> FILE gets command, UTC time, output, exit code
  local file="$1"; shift
  { printf '$ %s\n# utc=%s\n' "$*" "$(date -u +%FT%TZ)"; "$@" 2>&1; printf '# exit_code=%s\n' "$?"; } | tee "$file"
}
```

---

## TD01: one container you can explain

```bash
mkdir -p evidence/TD01
card evidence/TD01/01-docker-version.txt docker version
card evidence/TD01/01-docker-info.txt docker info --format 'server={{.Name}} os={{.OSType}}'
card evidence/TD01/01-pull.txt docker pull --platform "$COURSE_IMAGE_PLATFORM" "$NGINX_IMAGE"
card evidence/TD01/01-image-id.txt docker image inspect --format 'image_id={{.Id}} repo_digests={{json .RepoDigests}}' "$NGINX_IMAGE"
git rev-parse HEAD | tee evidence/TD01/git-sha.txt
card evidence/TD01/02-bash-n.txt bash -n scripts/td01-run.sh
card evidence/TD01/02-run.txt bash scripts/td01-run.sh
```

Inspection (step 3):
```bash
card evidence/TD01/03-ps.txt docker ps -a --filter name=td01-web
card evidence/TD01/03-inspect.txt docker inspect --format 'id={{.Id}} state={{.State.Status}} image={{.Config.Image}} bindings={{json .HostConfig.PortBindings}} labels={{json .Config.Labels}}' td01-web
card evidence/TD01/03-top.txt docker top td01-web
card evidence/TD01/03-port.txt docker port td01-web        # must show 127.0.0.1:8080, never 0.0.0.0
card evidence/TD01/03-logs.txt docker logs --tail 30 td01-web
```

**Four test cards** (step 4). Before each one, write your one-line *prediction*
in `OBSERVATIONS.md` (ID / state / HTTP / image still present), then run it:
```bash
docker inspect -f '{{.Id}}' td01-web | tee evidence/TD01/id-original.txt
# Card 1: HTTP works while running (expect exit 0)
card evidence/TD01/card1-http-running.txt curl --fail --silent --show-error --max-time 5 -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/
# Card 2: stop -> HTTP fails (expect non-zero exit, e.g. 7 = connection refused)
docker stop td01-web
card evidence/TD01/card2-http-stopped.txt curl --fail --silent --show-error --max-time 5 http://127.0.0.1:8080/
card evidence/TD01/card2-state.txt docker ps -a --filter name=td01-web --format '{{.ID}} {{.Status}}'
# Card 3: start the SAME object -> same ID, HTTP back
docker start td01-web
docker inspect -f '{{.Id}}' td01-web | tee evidence/TD01/id-after-start.txt
card evidence/TD01/card3-http-after-start.txt curl --fail --silent --show-error --max-time 5 -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/
# Card 4: remove + recreate from the script -> NEW ID, image still there, HTTP back
docker stop td01-web && docker rm td01-web
card evidence/TD01/card4-image-still-present.txt docker image inspect --format '{{.Id}}' "$NGINX_IMAGE"
bash scripts/td01-run.sh
docker inspect -f '{{.Id}}' td01-web | tee evidence/TD01/id-after-recreate.txt
card evidence/TD01/card4-http-recreated.txt curl --fail --silent --show-error --max-time 5 -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/
```

Clean exit (step 5) and integrity:
```bash
docker stop td01-web && docker rm td01-web          # only our object; never "docker system prune"
card evidence/TD01/05-clean.txt docker ps -a --filter label=course.lab=TD01
bash scripts/scan_submission.sh evidence/TD01 | tee evidence/TD01/secret-scan.txt
# Write evidence/TD01/OBSERVATIONS.md now (your words), THEN:
( cd evidence/TD01 && sha256sum -- *.txt OBSERVATIONS.md > SHA256SUMS )
```
OBSERVATIONS.md must say: which command proves the process runs (`top`), which proves the
binding (`port`), which proves HTTP (`curl`); why `start` kept the ID while recreate changed it;
the predictions vs. the results; anything that failed.

---

## TD02: build, test, publish the API image

Port 8080 must be free (TD01 removed). Steps 1 is already done in the Dockerfile.

```bash
mkdir -p evidence/TD02
release_sha="$(git rev-parse HEAD)"; echo "$release_sha" | tee evidence/TD02/release-sha.txt
local_image="delivery-api:$release_sha"
source_url=https://github.com/Emi15lie/DockerProject
git status --short | tee evidence/TD02/git-status.txt          # must be empty: build only committed source
build() {
  docker build --platform "$COURSE_IMAGE_PLATFORM" --progress=plain \
    --build-arg "PYTHON_IMAGE=$PYTHON_IMAGE" --build-arg "GIT_SHA=$release_sha" \
    --build-arg APP_VERSION=0.2.0 --build-arg "SOURCE_URL=$source_url" \
    --tag "$local_image" . 2>&1
}
build | tee evidence/TD02/build-first.txt                       # may already be partly cached: say so honestly
build | tee evidence/TD02/build-second.txt                      # compare: which steps say CACHED?
card evidence/TD02/image-inspect.txt docker image inspect "$local_image" \
  --format 'id={{.Id}} user={{.Config.User}} health={{json .Config.Healthcheck}} labels={{json .Config.Labels}} env={{json .Config.Env}}'
```

HTTP contract (step 3), database intentionally absent:
```bash
docker run -d --name td02-api --label course.lab=TD02 --label course.environment=course-lab \
  --env POSTGRES_PASSWORD=unused-td02-placeholder -p 127.0.0.1:8080:8000 "$local_image"
sleep 5
card evidence/TD02/http-healthz.txt curl --include --max-time 5 http://127.0.0.1:8080/healthz   # 200
card evidence/TD02/http-version.txt curl --include --max-time 5 http://127.0.0.1:8080/version   # git_sha == release-sha.txt
card evidence/TD02/http-readyz.txt  curl --include --max-time 10 http://127.0.0.1:8080/readyz   # 503 not_ready (no DB yet)
card evidence/TD02/runtime-user.txt docker exec td02-api id                                      # uid=10001
card evidence/TD02/port.txt docker port td02-api
docker logs --tail 30 td02-api > evidence/TD02/logs.txt 2>&1
docker rm -f td02-api
```

Publish by digest (step 4). Windows note: Docker Desktop's engine endpoint is
`npipe://...`, so the course block's `unix://` check would stop you; this version
accepts both. Use a **classic PAT with `write:packages`** (or fine-grained with
Packages: write) typed at the hidden prompt; it is never stored in a file.
```bash
read -r -p 'GitHub username: ' GHCR_USERNAME
PROJECT_REPOSITORY=emi15lie/dockerproject            # lower-case owner/repo
registry_image="ghcr.io/$PROJECT_REPOSITORY/delivery-api"
(
  set -euo pipefail; set +x
  endpoint="$(docker context inspect "$(docker context show)" --format '{{.Endpoints.docker.Host}}')"
  case "$endpoint" in unix://*|npipe://*) ;; *) echo "Stop: unexpected engine $endpoint"; exit 1;; esac
  export DOCKER_CONFIG="$(mktemp -d)"
  trap 'unset ghcr_token; docker logout ghcr.io >/dev/null 2>&1 || true; rm -rf -- "$DOCKER_CONFIG"' EXIT
  read -r -s -p 'GHCR package-write token: ' ghcr_token; printf '\n'
  printf '%s' "$ghcr_token" | docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
  unset ghcr_token
  docker tag "$local_image" "$registry_image:$release_sha"
  docker push "$registry_image:$release_sha" 2>&1 | tee evidence/TD02/push.txt
  docker image inspect "$registry_image:$release_sha" --format '{{json .RepoDigests}}' | tee evidence/TD02/repo-digests.txt
  read -r -p 'Paste the observed ghcr.io/...@sha256:... from above: ' digest_ref
  case "$digest_ref" in ghcr.io/*@sha256:*) ;; *) echo 'Expected a registry digest'; exit 1;; esac
  docker pull "$digest_ref" 2>&1 | tee evidence/TD02/pull-digest.txt
  printf 'DELIVERY_API_IMAGE=%s\n' "$digest_ref" > release.env
)
cat release.env
```
If the push is from Emilie's account, the package lands under her namespace; the repo
is public but the **package is private by default**. That is fine on this machine
(the image is cached), but CI and other machines need a login or a package made
public/linked to the repo (GitHub > Packages > delivery-api > Package settings).

Run by digest and repeat the HTTP checks:
```bash
set -a; . ./release.env; set +a
docker run -d --name td02-api --label course.lab=TD02 --label course.environment=course-lab \
  --env POSTGRES_PASSWORD=unused-td02-placeholder -p 127.0.0.1:8080:8000 "$DELIVERY_API_IMAGE"
sleep 5
card evidence/TD02/digest-http-version.txt curl --include --max-time 5 http://127.0.0.1:8080/version
card evidence/TD02/digest-http-healthz.txt curl --include --max-time 5 http://127.0.0.1:8080/healthz
docker rm -f td02-api
bash scripts/scan_submission.sh evidence/TD02 | tee evidence/TD02/secret-scan.txt
# Write evidence/TD02/OBSERVATIONS.md (your words), then:
( cd evidence/TD02 && sha256sum -- *.txt OBSERVATIONS.md > SHA256SUMS )
git add release.env && git commit -m "TD02: record published GHCR digest"
```
If GHCR fails: keep the redacted error in `evidence/TD02/`, write **BLOCKED** in
OBSERVATIONS.md, do **not** create `release.env`, and use the TD03 escape hatch
(`TD03_ALLOW_UNPUBLISHED_IMAGE=1 DELIVERY_API_IMAGE=$local_image`) knowing the claim is limited.

Then continue with `docs/TD03-RUNBOOK.md`.
