#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ "$(uname -s)" == Darwin ]] || exit 2
export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="$ROOT/native/handwriting_ocr/target"
OUT="$CARGO_TARGET_DIR/apple"
mkdir -p "$OUT"
python3 "$ROOT/scripts/prepare_apple_runtime.py" "$1"
build() {
  cargo rustc --manifest-path "$ROOT/native/handwriting_ocr/Cargo.toml" --locked --release --lib --target "$1" --crate-type staticlib
}
case "$1" in
  macos)
    export MACOSX_DEPLOYMENT_TARGET=14.0
    build aarch64-apple-darwin
    build x86_64-apple-darwin
    lipo -create "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/libhandwriting_ocr.a" "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/libhandwriting_ocr.a" -output "$OUT/libhandwriting_ocr_macos.a"
    if [[ -n "${TARGET_BUILD_DIR:-}" && -n "${FRAMEWORKS_FOLDER_PATH:-}" ]]; then
      mkdir -p "$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
      cp "$OUT/libonnxruntime.dylib" "$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/libonnxruntime.dylib"
      codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/libonnxruntime.dylib"
    fi
    ;;
  ios)
    export IPHONEOS_DEPLOYMENT_TARGET=15.1
    if [[ "${PLATFORM_NAME:-iphoneos}" == iphonesimulator ]]; then
      build aarch64-apple-ios-sim
      build x86_64-apple-ios
      lipo -create "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libhandwriting_ocr.a" "$CARGO_TARGET_DIR/x86_64-apple-ios/release/libhandwriting_ocr.a" -output "$OUT/libhandwriting_ocr_ios.a"
    else
      build aarch64-apple-ios
      cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libhandwriting_ocr.a" "$OUT/libhandwriting_ocr_ios.a"
    fi
    ;;
  *) exit 2 ;;
esac
if [[ -n "${TARGET_BUILD_DIR:-}" && -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/LICENSES"
  cp "$OUT/ONNX-Runtime-ThirdPartyNotices.txt" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/LICENSES/ONNX-Runtime-ThirdPartyNotices.txt"
  cp "$OUT/ONNX-Runtime-LICENSE.txt" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/LICENSES/ONNX-Runtime.txt"
fi
