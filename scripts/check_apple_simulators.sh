#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[[ "$(uname -s)" == Darwin ]] || exit 2
mkdir -p .cache/apple-ci
xcrun simctl list devices available --json > .cache/apple-ci/simulators.json
python3 - <<'PY' > .cache/apple-ci/selected-devices
import json
all=[d for ds in json.load(open('.cache/apple-ci/simulators.json'))['devices'].values() for d in ds if d.get('isAvailable')]
for kind in ['iPhone','iPad']:
 matches=[d for d in all if d['name'].startswith(kind)]
 if not matches:raise SystemExit('No available '+kind+' simulator')
 print(kind+' '+matches[0]['udid'])
PY
cd apps/local
flutter build ios --simulator --debug --dart-define=API_BASE_URL=http://127.0.0.1:65535/apps/annotations/v1 --dart-define=AUTH_BASE_URL=http://127.0.0.1:65535 --dart-define=DEVELOPMENT_MODE=false
app="$ROOT/apps/local/build/ios/iphonesimulator/Runner.app"
[[ -d "$app" ]] || app="$ROOT/apps/local/build/ios/iphonesimulator/Annotations.app"
[[ -d "$app" ]]
while read -r kind device; do
  xcrun simctl boot "$device"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" "$app"
  xcrun simctl launch "$device" com.asodya.annotations
  sleep 12
  xcrun simctl io "$device" screenshot "$ROOT/.cache/apple-ci/$kind-startup.png"
  ANNOTATIONS_APPLE_EVIDENCE_DIR="$ROOT/.cache/apple-ci" flutter drive --driver=test_driver/apple_driver.dart --target=integration_test/apple_delivery_test.dart -d "$device" --dart-define=API_BASE_URL=http://127.0.0.1:65535/apps/annotations/v1 --dart-define=AUTH_BASE_URL=http://127.0.0.1:65535 --dart-define=DEVELOPMENT_MODE=false
  xcrun simctl shutdown "$device"
done < "$ROOT/.cache/apple-ci/selected-devices"
