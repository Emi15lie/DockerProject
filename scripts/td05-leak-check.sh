#!/usr/bin/env bash
# TD05 step 4: prove the current password value appears in no evidence file.
# The lab's check, made safe for Git Bash on Windows. The checker container
# has no network, no capabilities, a read-only root, and reads the secret only
# through the "secret reader" group 20001. It prints file names, never values.
#
# usage: scripts/td05-leak-check.sh [DIR]     default DIR: evidence
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

dir="${1:-$APP_ROOT/evidence}"
[[ -d "$dir" ]] || die "$dir does not exist"
source_dir="$(cd -- "$dir" && pwd -P)"
command -v cygpath >/dev/null 2>&1 && source_dir="$(cygpath -m "$source_dir")"
secret_volume="${DELIVERY_SECRET_VOLUME:-docker-delivery_course-secret}"

docker run --rm --platform "$COURSE_IMAGE_PLATFORM" --network none --read-only \
  --user 65534:65534 --group-add 20001 --cap-drop ALL --security-opt no-new-privileges:true \
  --mount "type=volume,source=$secret_volume,target=/run/secrets,readonly" \
  --mount "type=bind,source=$source_dir,target=/evidence,readonly" \
  "$PYTHON_IMAGE" python -c '
from pathlib import Path
secret = Path("/run/secrets/postgres_password.txt").read_bytes().strip()
if not secret:
    raise SystemExit("STOP: protected password file is empty")
files = [p for p in Path("/evidence").rglob("*") if p.is_file()]
leaks = [str(p.relative_to("/evidence")) for p in files if secret in p.read_bytes()]
if leaks:
    print("STOP: remove the password from these evidence files:", *leaks, sep="\n")
    raise SystemExit(1)
print(f"PASS: the current password value was not found in {len(files)} local evidence files")'
