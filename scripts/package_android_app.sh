#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/package_helpers.sh"
APP_DIR="$ROOT_DIR/apps/local"
DIST_DIR="${ANNOTATIONS_DIST_DIR:-$ROOT_DIR/dist}"
APK="${ANNOTATIONS_ANDROID_APK:-$APP_DIR/build/app/outputs/flutter-apk/app-release.apk}"
ASSET="annotations-android.apk"
tmp_artifact=""
tmp_sums=""
tmp_certificate=""
APK_ANALYZER="${APKANALYZER:-apkanalyzer}"

usage() {
  cat <<'EOF'
Package an already-built, release-signed Android APK.

Build the release APK first with `flutter build apk --release` in apps/local.
Do not add --no-pub: then Flutter keeps the plugin list of the last pub get,
which has the test-only plugins (integration_test), and the build fails.
The release signing settings must be provided through the ANNOTATIONS_RELEASE_*
environment variables. This script verifies the APK signature and writes a
SHA256SUMS file alongside the package.

Optional paths:
  ANNOTATIONS_ANDROID_APK
  ANNOTATIONS_DIST_DIR
EOF
}

fail() {
  printf 'package_android_app: %s\n' "$*" >&2
  exit 2
}

cleanup() {
  [[ -z "$tmp_artifact" ]] || rm -f "$tmp_artifact"
  [[ -z "$tmp_sums" ]] || rm -f "$tmp_sums"
  [[ -z "$tmp_certificate" ]] || rm -f "$tmp_certificate"
}
trap cleanup EXIT

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi
[[ $# -eq 0 ]] || { usage >&2; exit 2; }

for key in \
  ANNOTATIONS_RELEASE_KEYSTORE_PATH \
  ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD \
  ANNOTATIONS_RELEASE_KEY_ALIAS \
  ANNOTATIONS_RELEASE_KEY_PASSWORD; do
  [[ -n "${!key:-}" ]] || fail "required release signing setting is missing: $key"
done
[[ -f "$ANNOTATIONS_RELEASE_KEYSTORE_PATH" ]] || fail 'release signing keystore is not a file'
[[ -f "$APK" && ! -L "$APK" ]] || fail 'release APK is missing or is a symbolic link'
command -v apksigner >/dev/null 2>&1 || fail 'apksigner from the Android SDK build-tools must be on PATH'
command -v keytool >/dev/null 2>&1 || fail 'keytool from the JDK must be on PATH'
command -v openssl >/dev/null 2>&1 || fail 'openssl must be on PATH'
if ! command -v "$APK_ANALYZER" >/dev/null 2>&1; then
  for sdk_root in "${ANDROID_SDK_ROOT:-}" "${ANDROID_HOME:-}"; do
    candidate="${sdk_root:+$sdk_root/cmdline-tools/latest/bin/apkanalyzer}"
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      APK_ANALYZER="$candidate"
      break
    fi
  done
fi
command -v "$APK_ANALYZER" >/dev/null 2>&1 || fail 'apkanalyzer from the Android SDK command-line tools must be on PATH (or set APKANALYZER)'

mkdir -p "$DIST_DIR"
if [[ -L "$DIST_DIR/$ASSET" ]]; then
  fail "refusing to replace a symbolic link at $ASSET"
fi
tmp_artifact="$(mktemp "$DIST_DIR/.annotations-android.XXXXXX.apk")"
cp -- "$APK" "$tmp_artifact"
chmod 0644 "$tmp_artifact"

# Verify the staged bytes so a change to the input path after verification
# cannot substitute different content in the published package.
signer_report="$(apksigner verify --verbose --print-certs "$tmp_artifact" 2>/dev/null)" || fail 'release APK signature verification failed'
printf '%s\n' "$signer_report" | grep -q '^Verified using v2 scheme (APK Signature Scheme v2): true$' || fail 'release APK must be signed with v2 scheme'
printf '%s\n' "$signer_report" | grep -q '^Verified using v3 scheme (APK Signature Scheme v3): true$' || fail 'release APK must be signed with v3 scheme'
application_id="$("$APK_ANALYZER" manifest application-id "$tmp_artifact" 2>/dev/null)" || fail 'could not read APK application id'
[[ "$application_id" == 'com.asodya.annotations' ]] || fail 'release APK application id is not com.asodya.annotations'
debuggable="$("$APK_ANALYZER" manifest debuggable "$tmp_artifact" 2>/dev/null)" || fail 'could not read APK debuggable flag'
[[ "$debuggable" == false ]] || fail 'release APK must not be debuggable'
signer_count="$(printf '%s\n' "$signer_report" | awk '/^Signer #[0-9][0-9]* certificate SHA-256 digest:/ { count++ } END { print count + 0 }')"
[[ "$signer_count" == 1 ]] || fail 'release APK must have exactly one signer'
apk_signer_digest="$(printf '%s\n' "$signer_report" | awk -F': ' '/^Signer #1 certificate SHA-256 digest:/ { print tolower($2) }')"
[[ "$apk_signer_digest" =~ ^[[:xdigit:]]{64}$ ]] || fail 'could not read release APK signer certificate digest'
tmp_certificate="$(mktemp)"
keytool -exportcert \
  -alias "$ANNOTATIONS_RELEASE_KEY_ALIAS" \
  -keystore "$ANNOTATIONS_RELEASE_KEYSTORE_PATH" \
  -storepass:env ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD \
  -file "$tmp_certificate" >/dev/null 2>&1 || fail 'could not read certificate for configured release alias'
expected_signer_digest="$(openssl dgst -sha256 "$tmp_certificate" | awk '{ print tolower($NF) }')"
[[ "$apk_signer_digest" == "$expected_signer_digest" ]] || fail 'release APK signer does not match the configured release alias'
rm -f "$tmp_certificate"
tmp_certificate=""

mv -f "$tmp_artifact" "$DIST_DIR/$ASSET"
tmp_artifact=""

tmp_sums="$(mktemp "$DIST_DIR/.SHA256SUMS.XXXXXX")"
write_package_checksums "$DIST_DIR" android > "$tmp_sums" || fail 'could not calculate package checksums'
mv -f "$tmp_sums" "$DIST_DIR/SHA256SUMS"
tmp_sums=""
printf 'Packaged %s\n' "$ASSET"
