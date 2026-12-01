#!/usr/bin/env bash
# TD05 step 2: SBOM + vulnerability scan of the EXACT running digest, without
# giving the scanner the Docker socket. Same commands as the lab, made safe for
# Git Bash on Windows (bind-mount source converted to a Windows path).
#
# usage: scripts/td05-scan.sh [OUT_DIR]     default OUT_DIR: evidence/TD05
# Writes: image-under-review.txt, sbom.cdx.json, vulnerabilities.json,
#         scanned-digest.txt, scanner-stderr.txt, scanner-artifacts.sha256
set -Eeuo pipefail
. "$(dirname -- "$0")/delivery-common.sh"

out="${1:-$APP_ROOT/evidence/TD05}"
mkdir -p -- "$out"

image="$(resolve_image)" || die "no image to scan"
is_digest_ref "$image" || die "not an immutable digest: $image"
running="$(running_image 2>/dev/null || true)"
if [[ -n "$running" && "$running" != "$image" ]]; then
  die "running API ($running) differs from the image to scan ($image); stop before scanning"
fi
printf 'captured_at_utc=%s\nimage=%s\nrunning=%s\n' "$(date -u +%FT%TZ)" "$image" "${running:-not-running}" \
  | tee "$out/image-under-review.txt"

scan_dir="$(mktemp -d)"
trap 'rm -f -- "$scan_dir/api.tar"; rmdir -- "$scan_dir" 2>/dev/null || true' EXIT
# docker.exe is a native Windows program: give it Windows paths under Git Bash.
mount_source="$scan_dir"
command -v cygpath >/dev/null 2>&1 && mount_source="$(cygpath -m "$scan_dir")"
docker image save --output "$mount_source/api.tar" "$image"
test -s "$scan_dir/api.tar" || die "image export is empty"

trivy() {
  docker run --rm --platform "$COURSE_IMAGE_PLATFORM" \
    --mount "type=bind,source=$mount_source,target=/scan,readonly" \
    "$TRIVY_IMAGE" "$@"
}
note "scanner: $TRIVY_IMAGE"
{ echo "# utc=$(date -u +%FT%TZ) scanner=$TRIVY_IMAGE"; } > "$out/scanner-stderr.txt"
trivy image --input /scan/api.tar --format cyclonedx > "$out/sbom.cdx.json" 2>>"$out/scanner-stderr.txt"
trivy image --input /scan/api.tar --scanners vuln --format json > "$out/vulnerabilities.json" 2>>"$out/scanner-stderr.txt"

"$PYTHON" - "$out/sbom.cdx.json" "$out/vulnerabilities.json" <<'PY'
import json, sys
from collections import Counter
sbom = json.load(open(sys.argv[1], encoding="utf-8"))
assert sbom.get("bomFormat") == "CycloneDX" and isinstance(sbom.get("components"), list), "not a CycloneDX SBOM"
vulns = json.load(open(sys.argv[2], encoding="utf-8"))
assert isinstance(vulns, dict), "vulnerability report is not a JSON object"
counts = Counter(v["Severity"] for r in vulns.get("Results", []) for v in (r.get("Vulnerabilities") or []))
fixable = sum(1 for r in vulns.get("Results", []) for v in (r.get("Vulnerabilities") or [])
              if v["Severity"] in ("HIGH", "CRITICAL") and v.get("FixedVersion"))
print(f"SBOM components: {len(sbom['components'])}")
print("findings by severity:", dict(sorted(counts.items())) or "none")
print(f"HIGH/CRITICAL with a fixed version: {fixable}")
PY

printf '%s\n' "$image" > "$out/scanned-digest.txt"
( cd -- "$out" && sha256sum sbom.cdx.json vulnerabilities.json > scanner-artifacts.sha256 && sha256sum --check scanner-artifacts.sha256 )
note "DB/update messages from the scanner are in $(basename -- "$out")/scanner-stderr.txt; record them in OBSERVATIONS.md"
