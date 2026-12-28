#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/apps/local"

: "${APP_CONTEXT_KEY:?APP_CONTEXT_KEY from auth_apps appContextFernetKey is required for release Android login}"
for key in \
  ANNOTATIONS_RELEASE_KEYSTORE_PATH \
  ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD \
  ANNOTATIONS_RELEASE_KEY_ALIAS \
  ANNOTATIONS_RELEASE_KEY_PASSWORD; do
  [[ -n "${!key:-}" ]] || { printf 'build_android_app: missing %s\n' "$key" >&2; exit 2; }
done

AUTH_SETTINGS="$ROOT_DIR/../../auth_apps/lib/core/settings.dart"
if [[ -f "$AUTH_SETTINGS" ]]; then
  python3 - "$AUTH_SETTINGS" <<'PY'
import hashlib, os, pathlib, re, sys
txt = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
m = re.search(r"appContextFernetKey\s*=\s*['\"]([^'\"]+)['\"]", txt)
if not m:
    raise SystemExit("Could not locate appContextFernetKey in auth_apps settings.dart")
expected_hash = hashlib.sha256(m.group(1).encode("utf-8")).hexdigest()[:12]
actual_hash = hashlib.sha256(os.environ["APP_CONTEXT_KEY"].encode("utf-8")).hexdigest()[:12]
if actual_hash != expected_hash:
    raise SystemExit(f"APP_CONTEXT_KEY SHA-256 prefix mismatch: got {actual_hash}, expected {expected_hash}")
print(f"APP_CONTEXT_KEY SHA-256 prefix verified: {actual_hash}")
PY
fi

PUBSPEC_VERSION="$(awk '$1 == "version:" { print $2; exit }' "$APP_DIR/pubspec.yaml")"
BUILD_NAME="${BUILD_NAME:-${PUBSPEC_VERSION%%+*}}"
BUILD_TIMESTAMP="${BUILD_TIMESTAMP:-$(TZ=Asia/Bangkok date --iso-8601=seconds)}"

config="$(mktemp "${TMPDIR:-/tmp}/.annotations-android-defines.XXXXXX.json")"
trap 'rm -f "$config"' EXIT
python3 - "$config" "$BUILD_NAME" "$BUILD_TIMESTAMP" <<'PY'
import json, os, pathlib, sys
p = pathlib.Path(sys.argv[1])
p.chmod(0o600)
p.write_text(json.dumps({
    "APP_CONTEXT_KEY": os.environ["APP_CONTEXT_KEY"],
    "API_BASE_URL": os.environ.get("API_BASE_URL", "https://api.asodya.com/apps/annotations/v1"),
    "AUTH_BASE_URL": os.environ.get("AUTH_BASE_URL", "https://auth.asodya.com"),
    "BUILD_NAME": sys.argv[2],
    "BUILD_TIMESTAMP": sys.argv[3],
    "DEVELOPMENT_MODE": False,
}), encoding="utf-8")
PY

cd "$APP_DIR"
flutter build apk --release --dart-define-from-file="$config"
"$ROOT_DIR/scripts/package_android_app.sh"
