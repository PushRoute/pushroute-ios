#!/bin/sh
# Every released version has its section in CHANGELOG.md: each tag X.Y.Z, here or in the file of the tag itself, since the
# section of a patch is written in its release (scripts/release.py) and not on main. Without arguments it checks every tag of
# the repository (fetch them first); with one, that version only.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
missing=0
check() {
  section="^## $(printf '%s' "$1" | sed 's/\./\\./g')( |$)"
  if ! grep -qE "$section" "$here/CHANGELOG.md" \
    && ! git -C "$here" show "$1:CHANGELOG.md" 2>/dev/null | grep -qE "$section"; then
    echo "::error::CHANGELOG.md has no section '## $1'"
    missing=1
  fi
}
if [ $# -gt 0 ]; then
  check "$1"
else
  for tag in $(git -C "$here" tag --list '[0-9]*.[0-9]*.[0-9]*'); do check "$tag"; done
fi
exit $missing
