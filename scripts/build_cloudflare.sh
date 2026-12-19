#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLOUD_DIR="$ROOT_DIR/apps/cloud"

: "${APP_CONTEXT_KEY:?APP_CONTEXT_KEY from auth_apps appContextFernetKey is required for the browser login}"
AUTH_SETTINGS="$ROOT_DIR/../../auth_apps/lib/core/settings.dart"
if [ -f "$AUTH_SETTINGS" ]; then
  python3 - "$AUTH_SETTINGS" <<'PY'
import hashlib
import os
import pathlib
import re
import sys

txt = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
m = re.search(r"appContextFernetKey\s*=\s*['\"]([^'\"]+)['\"]", txt)
if not m:
    raise SystemExit("Could not locate appContextFernetKey in auth_apps settings.dart")
expected_hash = hashlib.sha256(m.group(1).encode("utf-8")).hexdigest()[:12]
actual_hash = hashlib.sha256(os.environ["APP_CONTEXT_KEY"].encode("utf-8")).hexdigest()[:12]
if actual_hash != expected_hash:
    raise SystemExit(
        f"APP_CONTEXT_KEY SHA-256 prefix mismatch: got {actual_hash}, expected {expected_hash}"
    )
print(f"APP_CONTEXT_KEY SHA-256 prefix verified: {actual_hash}")
PY
fi

PUBSPEC_VERSION="$(awk '$1 == "version:" { print $2; exit }' "$CLOUD_DIR/pubspec.yaml")"
BUILD_NAME="${BUILD_NAME:-${PUBSPEC_VERSION%%+*}}"
DEPLOYED_AT="${DEPLOYED_AT:-${BUILD_TIMESTAMP:-$(TZ=Asia/Bangkok date --iso-8601=seconds)}}"

"$ROOT_DIR/scripts/build_pdf_krilla.sh" wasm
cd "$CLOUD_DIR"
flutter build web --release --base-href / --no-web-resources-cdn --pwa-strategy=none \
  --dart-define=API_BASE_URL="${API_BASE_URL:-https://api.asodya.com/apps/annotations/v1}" \
  --dart-define=DEVELOPMENT_MODE=false \
  --dart-define=AUTH_BASE_URL="${AUTH_BASE_URL:-https://auth.asodya.com}" \
  --dart-define=APP_CONTEXT_KEY="${APP_CONTEXT_KEY:?APP_CONTEXT_KEY from the canonical .env is required for the browser login}" \
  --dart-define=BUILD_NAME="$BUILD_NAME" \
  --dart-define=BUILD_TIMESTAMP="$DEPLOYED_AT"

python3 - "$CLOUD_DIR/build/web/version.json" "$DEPLOYED_AT" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
deployed_at = sys.argv[2]
data = json.loads(path.read_text(encoding="utf-8"))
for key in ("app_name", "version", "build_number", "package_name"):
    if key in data and data[key] is not None:
        data[key] = str(data[key])
data["deployed_at"] = deployed_at
path.write_text(json.dumps(data, separators=(",", ":")) + "\n", encoding="utf-8")
PY

cp web/_worker.js web/_routes.json build/web/
cp "$ROOT_DIR/install.sh" build/web/install.sh
