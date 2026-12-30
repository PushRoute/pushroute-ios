#!/usr/bin/env bash
# Every action a workflow uses is fixed to a full commit, with its version in a comment: a tag or a branch can be moved
# to other code by its owner. Local actions (./...) and docker:// images are left alone.
# Usage: scripts/check-pinned-actions.sh [directory], .github by default.
set -euo pipefail
dir="${1:-.github}"
bad=$(grep -rnE '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*' "$dir" --include='*.yml' --include='*.yaml' \
  | grep -vE 'uses:[[:space:]]*["'\'']?(\./|docker://)' \
  | grep -vE 'uses:[[:space:]]*["'\'']?[^@[:space:]]+@[0-9a-f]{40}["'\'']?[[:space:]]+#[[:space:]]*v?[0-9]' || true)
if [ -n "$bad" ]; then
  echo "Actions not fixed to a full commit with its version in a comment (uses: owner/repo@<40 hex> # vX.Y.Z):" >&2
  echo "$bad" >&2
  exit 1
fi
echo "Every action is fixed to a commit."
