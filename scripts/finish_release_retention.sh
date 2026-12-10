#!/bin/bash
# Run after signed GitHub archive AND activation/full public verification.
# The pruner independently verifies archive, live API guard and current APK.
# Run after the activation process releases annotations-release.lock.
set -euo pipefail
version="${1:?version required}"
receipt="${2:?persistent receipt path required}"
repo="$(cd -- "$(dirname -- "$0")/.." && pwd)"
workspace="$(cd -- "$repo/../.." && pwd)"
exec "$workspace/fsm/.venv/bin/python" "$repo/scripts/prune_archived_android.py" --workspace "$workspace" --require-current-version "$version" --apply --receipt "$receipt"
