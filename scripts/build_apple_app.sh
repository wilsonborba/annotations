#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[[ "$(uname -s)" == Darwin ]] || { echo 'Apple builds require macOS.' >&2; exit 2; }
mode="${1:-}"
[[ $# -eq 1 && ( "$mode" == macos || "$mode" == ios || "$mode" == ios-simulator ) || $# -eq 2 && "$mode" == ios-login-smoke && "${2:-}" =~ ^[0-9A-Fa-f-]{36}$ ]] || { echo 'Usage: build_apple_app.sh macos|ios|ios-simulator|ios-login-smoke SIMULATOR_UUID' >&2; exit 2; }
: "${APP_CONTEXT_KEY:?The approved client app-context build setting is required.}"
mkdir -p .cache/apple-ci dist
python3 - <<'PYSCOPE' > dist/apple-native-feature-scope.json
import json
print(json.dumps({'acceptance':'Startup, secure native login and ordinary app entry; further features require separate QA','native_modules':['pdf_krilla'],'deferred_features':['Apple handwriting OCR module and genuine model inference'],'non_apple_ocr_unchanged':True},indent=2))
PYSCOPE
config="$(mktemp "$ROOT/.cache/apple-ci/.build-defines.XXXXXX")"
trap 'rm -f "$config"' EXIT
python3 - "$config" "$mode" <<'PY'
import base64,datetime,json,os,pathlib,sys
version=next(line.split(':',1)[1].strip() for line in pathlib.Path('apps/local/pubspec.yaml').read_text().splitlines() if line.startswith('version:')).split('+')[0]
key=os.environ['APP_CONTEXT_KEY']
if os.environ.get('GITHUB_ACTIONS')=='true':
 print('::add-mask::'+base64.b64encode(('APP_CONTEXT_KEY='+key).encode()).decode())
p=pathlib.Path(sys.argv[1]);p.chmod(0o600)
p.write_text(json.dumps({'APP_CONTEXT_KEY':key,'API_BASE_URL':'https://api.asodya.com/apps/annotations/v1','AUTH_BASE_URL':'https://auth.asodya.com','BUILD_NAME':version,'BUILD_TIMESTAMP':datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=7))).isoformat(timespec='seconds'),'DEVELOPMENT_MODE':False,'APPLE_AUTH_LAUNCH_QA':sys.argv[2]=='ios-login-smoke'}))
PY
# Keep complete build output private; emit only bounded, redacted diagnostics on failure.
run_logged_build() {
  local kind="$1" log="$ROOT/.cache/apple-ci/$1-build.log"
  shift
  if "$@" >"$log" 2>&1; then
    printf 'Apple release build completed.\n'
    return 0
  fi
  if [[ "$kind" == ios && -d "$ROOT/.cache/apple-ci/Annotations.xcarchive/Products/Applications" ]]; then
    mkdir -p "$ROOT/dist"
    ditto -c -k --sequesterRsrc --keepParent "$ROOT/.cache/apple-ci/Annotations.xcarchive" "$ROOT/dist/annotations-ios-partial-unsigned.xcarchive.zip"
  fi
  python3 - "$log" <<'PYLOG'
import base64,os,re,sys
from pathlib import Path
text=Path(sys.argv[1]).read_text(errors='replace')
text=re.sub(r'(https://auth\.asodya\.com/[^\s\"<>?]*)(?:\?[^\s\"<>]*)',r'\1?[query omitted]',text)
key=os.environ.get('APP_CONTEXT_KEY','')
if key:
 for secret in [key,base64.b64encode(('APP_CONTEXT_KEY='+key).encode()).decode()]:
  text=text.replace(secret,'[redacted]')
lines=text.splitlines(); selected=[]
pattern=re.compile(r'error[:\[]|exception|traceback|runtimeerror|NU[0-9]{4}|failed to|undefined symbol|duplicate symbol|PhaseScriptExecution.*failed',re.I)
for index,line in enumerate(lines):
 if pattern.search(line):
  for context in lines[max(0,index-1):min(len(lines),index+4)]:
   if 'DART_DEFINES' not in context and context not in selected:selected.append(context[:1600])
print('Apple build failed; filtered native diagnostics:')
print('\n'.join(selected[-120:]) or 'No classified diagnostic found; retain the private build log for operator review.')
PYLOG
  return 1
}
cd apps/local
case "$1" in
  macos)
    run_logged_build macos flutter build macos --release --dart-define-from-file="$config" --verbose
    python3 "$ROOT/scripts/ensure_macos_monterey_compat.py" "$ROOT/apps/local/build/macos/Build/Products/Release/Annotations.app" "$ROOT"
    codesign --force --deep --sign - --entitlements "$ROOT/apps/local/macos/Runner/Release.entitlements" "$ROOT/apps/local/build/macos/Build/Products/Release/Annotations.app"
    ;;
  ios-simulator)
    run_logged_build ios-simulator flutter build ios --simulator --debug --dart-define-from-file="$config" --verbose
    app="$ROOT/apps/local/build/ios/iphonesimulator/Runner.app"
    [[ -d "$app" ]] || app="$ROOT/apps/local/build/ios/iphonesimulator/Annotations.app"
    [[ -x "$app/Runner" || -x "$app/Annotations" ]]
    mkdir -p "$ROOT/dist"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$ROOT/dist/annotations-ios-simulator-only.app.zip"
    shasum -a 256 "$ROOT/dist/annotations-ios-simulator-only.app.zip" > "$ROOT/dist/ios-simulator-SHA256SUMS"
    python3 "$ROOT/scripts/describe_apple_simulator.py" "$app" > "$ROOT/dist/annotations-ios-simulator-only.json"
    ;;
  ios-login-smoke)
    ANNOTATIONS_APPLE_EVIDENCE_DIR="$ROOT/.cache/apple-ci" run_logged_build ios-login-smoke flutter drive --driver=test_driver/apple_driver.dart --target=integration_test/apple_delivery_test.dart -d "$2" --dart-define-from-file="$config" --verbose
    ;;
  ios)
    run_logged_build ios-config flutter build ios --release --config-only --no-codesign --dart-define-from-file="$config" --verbose
    archive="$ROOT/.cache/apple-ci/Annotations.xcarchive"
    run_logged_build ios xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
      -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= archive
    mkdir -p "$ROOT/dist"
    [[ -n "$archive" ]] || { echo 'Unsigned Xcode archive missing.' >&2; exit 2; }
    ditto -c -k --sequesterRsrc --keepParent "$archive" "$ROOT/dist/annotations-ios-unsigned.xcarchive.zip"
    ;;
esac
