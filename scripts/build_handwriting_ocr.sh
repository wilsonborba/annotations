#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE_DIR="$ROOT/native/handwriting_ocr"
TARGET_DIR="${CARGO_TARGET_DIR:-$CRATE_DIR/target}"

export CARGO_TARGET_DIR="$TARGET_DIR"

echo "Building libhandwriting_ocr.so (release)..."
cargo build --manifest-path "$CRATE_DIR/Cargo.toml" --release --offline
echo "  -> $TARGET_DIR/release/libhandwriting_ocr.so"
