#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLOUD_DIR="$ROOT_DIR/apps/cloud"

"$ROOT_DIR/scripts/build_pdf_krilla.sh" wasm
cd "$CLOUD_DIR"
flutter build web --release --base-href / --no-web-resources-cdn --pwa-strategy=none \
  --dart-define=API_BASE_URL="${API_BASE_URL:-https://api.asodya.com/apps/annotations/v1}" \
  --dart-define=DEVELOPMENT_MODE=false \
  --dart-define=AUTH_BASE_URL="${AUTH_BASE_URL:-https://auth.asodya.com}" \
  --dart-define=APP_CONTEXT_KEY="${APP_CONTEXT_KEY:?APP_CONTEXT_KEY from the canonical .env is required for the browser login}" \
  --dart-define=BUILD_NAME="${BUILD_NAME:-2.0.0}" \
  --dart-define=BUILD_TIMESTAMP="$(TZ=Asia/Bangkok date +'%Y-%m-%d %H:%M ICT')"

cp web/_worker.js web/_routes.json build/web/
cp "$ROOT_DIR/install.sh" build/web/install.sh
