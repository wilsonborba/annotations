#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DEPLOYED_AT="${DEPLOYED_AT:-${BUILD_TIMESTAMP:-$(TZ=Asia/Bangkok date --iso-8601=seconds)}}"
export DEPLOYED_AT
export BUILD_TIMESTAMP="$DEPLOYED_AT"

"$ROOT_DIR/scripts/build_cloudflare.sh"
exec python3 "$ROOT_DIR/scripts/cloudflare_deployer.py" \
  "${CLOUDFLARE_PAGES_PROJECT:-asodya-annotations}" \
  "$ROOT_DIR/apps/cloud/build/web" \
  --domain "${CLOUDFLARE_PAGES_DOMAIN:-annotations.asodya.com}" \
  --branch "${CLOUDFLARE_PAGES_BRANCH:-main}" \
  --timestamp "$DEPLOYED_AT"
