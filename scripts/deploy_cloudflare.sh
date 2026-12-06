#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

"$ROOT_DIR/scripts/build_cloudflare.sh"
exec python3 "$ROOT_DIR/scripts/cloudflare_deployer.py" \
  "${CLOUDFLARE_PAGES_PROJECT:-asodya-annotations}" \
  "$ROOT_DIR/apps/cloud/build/web" \
  --domain "${CLOUDFLARE_PAGES_DOMAIN:-annotations.asodya.com}" \
  --branch "${CLOUDFLARE_PAGES_BRANCH:-main}" \
  --timestamp "${BUILD_TIMESTAMP:-$(TZ=Asia/Bangkok date +'%Y-%m-%d %H:%M ICT')}"
