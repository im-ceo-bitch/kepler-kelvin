#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/LightNode/ffi"
command -v xcodebuild >/dev/null; command -v cargo >/dev/null; command -v rustup >/dev/null
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/headers"; cp include/spyder_light_node.h "$WORK/headers/"
printf 'module SpyderIdentityLightFFI { header "spyder_light_node.h" export * }\n' > "$WORK/headers/module.modulemap"
export CARGO_TARGET_DIR="$WORK/target"
cargo test --locked
for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin; do
  rustup target add "$target"
  cargo build --release --locked --target "$target" --lib
done
lib=libspyder_light_node_ffi.a
xcrun lipo -create "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/$lib" "$CARGO_TARGET_DIR/x86_64-apple-ios/release/$lib" -output "$WORK/ios-sim.a"
xcrun lipo -create "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/$lib" "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/$lib" -output "$WORK/macos.a"
xcodebuild -create-xcframework -library "$CARGO_TARGET_DIR/aarch64-apple-ios/release/$lib" -headers "$WORK/headers" -library "$WORK/ios-sim.a" -headers "$WORK/headers" -library "$WORK/macos.a" -headers "$WORK/headers" -output "$WORK/SpyderIdentityLightFFI.xcframework"
rm -rf "$ROOT/LightNode/SpyderIdentityLightFFI.xcframework"
mv "$WORK/SpyderIdentityLightFFI.xcframework" "$ROOT/LightNode/"
