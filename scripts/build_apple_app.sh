#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[[ "$(uname -s)" == Darwin ]] || { echo 'Apple builds require macOS.' >&2; exit 2; }
[[ $# -eq 1 && ( "$1" == macos || "$1" == ios ) ]] || { echo 'Usage: build_apple_app.sh macos|ios' >&2; exit 2; }
: "${APP_CONTEXT_KEY:?The approved client app-context build setting is required.}"
mkdir -p .cache/apple-ci
config="$(mktemp "$ROOT/.cache/apple-ci/.build-defines.XXXXXX")"
trap 'rm -f "$config"' EXIT
python3 - "$config" <<'PY'
import base64,datetime,json,os,pathlib,sys
version=next(line.split(':',1)[1].strip() for line in pathlib.Path('apps/local/pubspec.yaml').read_text().splitlines() if line.startswith('version:')).split('+')[0]
key=os.environ['APP_CONTEXT_KEY']
if os.environ.get('GITHUB_ACTIONS')=='true':
 print('::add-mask::'+base64.b64encode(('APP_CONTEXT_KEY='+key).encode()).decode())
p=pathlib.Path(sys.argv[1]);p.chmod(0o600)
p.write_text(json.dumps({'APP_CONTEXT_KEY':key,'API_BASE_URL':'https://api.asodya.com/apps/annotations/v1','AUTH_BASE_URL':'https://auth.asodya.com','BUILD_NAME':version,'BUILD_TIMESTAMP':datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=7))).strftime('%Y-%m-%d %H:%M +07'),'DEVELOPMENT_MODE':False}))
PY
cd apps/local
case "$1" in
  macos) flutter build macos --release --dart-define-from-file="$config" ;;
  ios)
    flutter build ipa --release --no-codesign --dart-define-from-file="$config"
    mkdir -p "$ROOT/dist"
    archive="$(find build/ios/archive -maxdepth 1 -name '*.xcarchive' -type d -print -quit)"
    [[ -n "$archive" ]] || { echo 'Unsigned Xcode archive missing.' >&2; exit 2; }
    ditto -c -k --sequesterRsrc --keepParent "$archive" "$ROOT/dist/annotations-ios-unsigned.xcarchive.zip"
    ;;
esac
