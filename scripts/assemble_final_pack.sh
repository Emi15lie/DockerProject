#!/usr/bin/env bash
# Assemble final-docker-delivery-pack/ from the versioned definitions, runbooks
# and the team's OWN evidence. Copies, never invents: missing evidence stays
# missing and is listed at the end.
#
# usage: scripts/assemble_final_pack.sh
# Re-runnable: definitions/, evidence/, runbooks/, security/ are refreshed;
# claims-index.md and FINAL_OBSERVATIONS.md are created once from templates and
# then left alone (they are yours to edit).
set -Eeuo pipefail
. "$(dirname -- "$0")/course-env.sh"
cd -- "$APP_ROOT"

pack=final-docker-delivery-pack
mkdir -p "$pack"
rm -rf -- "${pack:?}/definitions" "${pack:?}/evidence" "${pack:?}/runbooks" "${pack:?}/security"
mkdir -p "$pack"/{definitions,evidence,runbooks,security}

# 1. Versioned definitions (what the reviewer replays).
definitions=(
  Dockerfile .dockerignore compose.yaml nginx/nginx.conf gunicorn.conf.py
  db/init/001-schema.sql .github/workflows/container-delivery.yml
  versions.env requirements.txt requirements.in .env.example .gitattributes
)
for f in "${definitions[@]}" scripts/*.sh scripts/*.py; do
  [[ -f "$f" ]] || continue
  mkdir -p "$pack/definitions/$(dirname -- "$f")"
  cp -- "$f" "$pack/definitions/$f"
done
[[ -f release.env ]] && cp release.env "$pack/definitions/release.env"
git rev-parse HEAD > "$pack/definitions/SOURCE_COMMIT"

# 2. Runbooks.
cp docs/*.md "$pack/runbooks/" 2>/dev/null || true

# 3. Evidence: text/JSON/Markdown only (no dumps, archives, SQL or secrets).
missing=()
for lab in TD01 TD02 TD03 TD04 TD05 TD06 FINAL; do
  if [[ -d "evidence/$lab" ]]; then
    (cd evidence && find "$lab" -type f \( -name '*.txt' -o -name '*.json' -o -name '*.md' \
       -o -name '*.yaml' -o -name '*.sha256' -o -name 'SHA256SUMS' -o -name '*.log' \) -print0) \
    | while IFS= read -r -d '' f; do
        mkdir -p "$pack/evidence/$(dirname -- "$f")"
        cp -- "evidence/$f" "$pack/evidence/$f"
      done
    [[ -s "evidence/$lab/OBSERVATIONS.md" || "$lab" == FINAL ]] || missing+=("evidence/$lab/OBSERVATIONS.md")
  else
    missing+=("evidence/$lab/")
  fi
done

# 4. SBOM of the active digest (lab rule: the scanned digest must be the active one).
if [[ -s evidence/TD05/sbom.cdx.json ]]; then
  cp evidence/TD05/sbom.cdx.json "$pack/security/sbom.cdx.json"
  [[ -s evidence/TD05/TRIAGE.md ]] && cp evidence/TD05/TRIAGE.md "$pack/security/TRIAGE.md"
  [[ -s evidence/TD05/THREAT_MODEL.md ]] && cp evidence/TD05/THREAT_MODEL.md "$pack/security/THREAT_MODEL.md"
else
  missing+=("evidence/TD05/sbom.cdx.json")
fi

# 5. Team-owned documents, created once.
[[ -f "$pack/claims-index.md" ]] || cp docs/templates/claims-index.md "$pack/claims-index.md"
[[ -f "$pack/FINAL_OBSERVATIONS.md" ]] || cp docs/templates/FINAL_OBSERVATIONS.md "$pack/FINAL_OBSERVATIONS.md"

# 6. Manifest over everything in the pack.
(cd "$pack" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z | xargs -0 sha256sum > MANIFEST.sha256)

# 7. Safety: course scanner over the pack.
bash scripts/scan_submission.sh "$pack"

echo "pack: $pack ($(wc -l < "$pack/MANIFEST.sha256") files, manifest MANIFEST.sha256)"
if ((${#missing[@]})); then
  printf 'MISSING (run the labs, do not invent): %s\n' "${missing[@]}"
fi
grep -c 'TBD' "$pack/claims-index.md" >/dev/null 2>&1 && echo "claims-index.md still has TBD cells to fill from your evidence"
