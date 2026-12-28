#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/annotations-android-package-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin"
cat > "$work/bin/apksigner" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
apk="${@: -1}"
[[ "$1" == verify ]]
if grep -q '^signature=invalid$' "$apk"; then
  exit 1
fi
verified_hash="$(sha256sum "$apk" | awk '{print $1}')"
printf '%s\n' "$verified_hash" > "$APK_VERIFIED_HASH_FILE"
if [[ "${MUTATE_SOURCE_AFTER_VERIFY:-0}" == 1 ]]; then
  printf 'application_id=com.asodya.annotations\ndebuggable=false\nsignature=mutated-after-verify\n' > "$APK_SOURCE_PATH"
fi
if [[ "${APK_SIGNER_OVERRIDE:-}" != '' ]]; then
  signer_digest="$APK_SIGNER_OVERRIDE"
else
  signer_digest="$(openssl dgst -sha256 "$APK_FIXTURE_CERT" | awk '{print tolower($NF)}')"
fi
printf 'Verified using v2 scheme (APK Signature Scheme v2): true\n'
printf 'Verified using v3 scheme (APK Signature Scheme v3): %s\n' "${APK_V3_OVERRIDE:-true}"
printf 'Signer #1 certificate SHA-256 digest: %s\n' "$signer_digest"
EOF

cat > "$work/bin/keytool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
while (($#)); do
  if [[ "$1" == -file ]]; then
    shift
    out="${1:?missing -file path}"
    break
  fi
  shift
done
[[ -n "$out" ]]
cp -- "$APK_FIXTURE_CERT" "$out"
EOF

cat > "$work/bin/apkanalyzer" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == manifest ]]
operation="$2"
apk="$3"
case "$operation" in
  application-id) sed -n 's/^application_id=//p' "$apk" ;;
  debuggable) sed -n 's/^debuggable=//p' "$apk" ;;
  *) exit 2 ;;
esac
EOF
chmod 0755 "$work/bin/apksigner" "$work/bin/keytool" "$work/bin/apkanalyzer"

printf 'fixture certificate bytes\n' > "$work/certificate.der"
printf 'fixture keystore\n' > "$work/keystore"
export PATH="$work/bin:$PATH"
export APK_FIXTURE_CERT="$work/certificate.der"
export ANNOTATIONS_RELEASE_KEYSTORE_PATH="$work/keystore"
export ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD='fixture-store-password'
export ANNOTATIONS_RELEASE_KEY_ALIAS='fixture-alias'
export ANNOTATIONS_RELEASE_KEY_PASSWORD='fixture-key-password'

fail() {
  printf 'test_package_android_app: %s\n' "$*" >&2
  exit 1
}

write_apk_fixture() {
  local path="$1" app_id="$2" debuggable="$3" signature="${4:-valid}"
  printf 'application_id=%s\ndebuggable=%s\nsignature=%s\n' \
    "$app_id" "$debuggable" "$signature" > "$path"
}

expect_rejected() {
  local name="$1" app_id="$2" debuggable="$3" signature="$4" signer_override="${5:-}"
  local case_dir="$work/$name"
  mkdir -p "$case_dir/dist"
  local source="$case_dir/input.apk"
  write_apk_fixture "$source" "$app_id" "$debuggable" "$signature"
  export ANNOTATIONS_ANDROID_APK="$source"
  export ANNOTATIONS_DIST_DIR="$case_dir/dist"
  export APK_SOURCE_PATH="$source"
  export APK_VERIFIED_HASH_FILE="$case_dir/verified.sha256"
  export APK_SIGNER_OVERRIDE="$signer_override"
  if "$ROOT_DIR/scripts/package_android_app.sh" > "$case_dir/stdout.log" 2> "$case_dir/stderr.log"; then
    fail "$name fixture was accepted"
  fi
  [[ ! -e "$case_dir/dist/annotations-android.apk" ]] || fail "$name fixture left a package artifact"
  [[ ! -e "$case_dir/dist/SHA256SUMS" ]] || fail "$name fixture left a checksum file"
}

success_dir="$work/success"
mkdir -p "$success_dir/dist"
success_source="$success_dir/input.apk"
write_apk_fixture "$success_source" 'com.asodya.annotations' false valid
export ANNOTATIONS_ANDROID_APK="$success_source"
export ANNOTATIONS_DIST_DIR="$success_dir/dist"
export APK_SOURCE_PATH="$success_source"
export APK_VERIFIED_HASH_FILE="$success_dir/verified.sha256"
export APK_SIGNER_OVERRIDE=''
export MUTATE_SOURCE_AFTER_VERIFY=1
"$ROOT_DIR/scripts/package_android_app.sh" > "$success_dir/stdout.log"
packaged_hash="$(sha256sum "$success_dir/dist/annotations-android.apk" | awk '{print $1}')"
verified_hash="$(cat "$APK_VERIFIED_HASH_FILE")"
[[ "$packaged_hash" == "$verified_hash" ]] || fail 'packaged bytes differ from the bytes verified by apksigner'
grep -q '^application_id=com.asodya.annotations$' "$success_dir/dist/annotations-android.apk" || fail 'packaged fixture has the wrong app id'
[[ "$(awk -v name=annotations-android.apk '$2 == name {print $1}' "$success_dir/dist/SHA256SUMS")" == "$packaged_hash" ]] || fail 'SHA256SUMS does not match packaged fixture'

expect_rejected wrong-application-id com.example.other false valid
expect_rejected debuggable com.asodya.annotations true valid
expect_rejected invalid-signature com.asodya.annotations false invalid
expect_rejected wrong-signer com.asodya.annotations false valid "$(printf '0%.0s' {1..64})"

printf 'Android package fixture sabotage checks passed (1 success, 4 rejected fixtures)\n'
