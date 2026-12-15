#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[[ "$(uname -s)" == Darwin ]] || exit 2
mkdir -p .cache/apple-ci
xcrun simctl list devices available --json > .cache/apple-ci/simulators.json
python3 - <<'PYDEV' > .cache/apple-ci/selected-devices
import json
all=[d for ds in json.load(open('.cache/apple-ci/simulators.json'))['devices'].values() for d in ds if d.get('isAvailable')]
for kind in ['iPhone','iPad']:
 matches=[d for d in all if d['name'].startswith(kind)]
 if not matches:raise SystemExit('No available '+kind+' simulator')
 print(kind+' '+matches[0]['udid'])
PYDEV
app="$ROOT/apps/local/build/ios/iphonesimulator/Runner.app"
[[ -d "$app" ]] || app="$ROOT/apps/local/build/ios/iphonesimulator/Annotations.app"
observer=''
cleanup() { [[ -z "$observer" ]] || kill "$observer" 2>/dev/null || true; }
trap cleanup EXIT
while read -r kind device; do
  xcrun simctl boot "$device"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" "$app"
  xcrun simctl launch "$device" com.asodya.annotations
  sleep 12
  xcrun simctl io "$device" screenshot "$ROOT/.cache/apple-ci/$kind-startup.png"
  python3 "$ROOT/scripts/apple_simulator_browser_observer.py" "$device" "$kind" "$ROOT/.cache/apple-ci" &
  observer=$!
  bash scripts/build_apple_app.sh ios-login-smoke "$device"
  wait "$observer"
  observer=''
  xcrun simctl shutdown "$device"
done < "$ROOT/.cache/apple-ci/selected-devices"
