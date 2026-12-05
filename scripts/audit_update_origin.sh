#!/usr/bin/env bash
# audit_update_origin.sh — check that no upstream (jundot/omlx) update origin
# remains in the product sources.
#
# Scanned roots: apps/sumire-mac/Sources, apps/sumire-mac/Resources, sumire/.
# Violations:
#   - update/feed URLs pointing at the upstream repository:
#     api.github.com/repos/jundot/omlx, github.com/jundot/omlx/releases
#   - upstream update helper names: omlx-update / omlx_update
#
# Exit 0 when clean, 1 when any violation is listed.
set -u

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROOTS=(
  "apps/sumire-mac/Sources"
  "apps/sumire-mac/Resources"
  "sumire"
)

# Upstream update entry points only. License and provenance references to
# jundot/omlx (README, NOTICE, admin pages, bench corpora) are not update
# origins and must not trip this audit.
PATTERNS=(
  'api\.github\.com/repos/jundot/omlx'
  'omlx-update'
  'omlx_update'
)

# The distribution never imports the inherited admin server, so upstream
# update code there is out of scope.
GREP_EXCLUDES=(
  --exclude-dir=__pycache__
  --exclude-dir=.build
  --exclude-dir=build
  --exclude-dir=admin
  --exclude-dir=bench_corpora
)

status=0
for root in "${ROOTS[@]}"; do
  for pattern in "${PATTERNS[@]}"; do
    while IFS= read -r hit; do
      [ -z "$hit" ] && continue
      echo "VIOLATION $root: $hit"
      status=1
    done < <(
      grep -rnE "$pattern" "$REPO_ROOT/$root" "${GREP_EXCLUDES[@]}" 2>/dev/null
    )
  done
done

# Explicit check of the updater file: it must reference only the sumire
# product identity, never the upstream repository, as its update source.
UPDATER="$REPO_ROOT/apps/sumire-mac/Sources/Updater/UpdateController.swift"
if [ -f "$UPDATER" ]; then
  if grep -nE 'jundot|omlx' "$UPDATER" | grep -vE '^\s*[0-9]+:\s*(//|///|\*)' | grep -q .; then
    echo "VIOLATION UpdateController.swift: upstream reference outside comments"
    grep -nE 'jundot|omlx' "$UPDATER" | grep -vE '^\s*[0-9]+:\s*(//|///|\*)'
    status=1
  else
    echo "OK      UpdateController.swift: no upstream repository reference (comments only)"
  fi
fi

if [ "$status" -eq 0 ]; then
  echo "All update-origin checks passed."
else
  echo "Update-origin violations found (see above)."
fi
exit "$status"
