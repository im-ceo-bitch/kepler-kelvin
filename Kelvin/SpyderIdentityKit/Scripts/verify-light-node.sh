#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
command -v xcodebuild >/dev/null || { echo 'macOS / Xcode required' >&2; exit 1; }
command -v cargo >/dev/null || { echo 'Rust required' >&2; exit 1; }
# Verify the underlying chain protocol separately from the FFI.
(cd LightNode/chain && cargo test --locked --test identity_block01 --test identity_block02 --test identity_block03_05 --test messenger_light_node --test messenger_names)
bash Scripts/build-light-node.sh
export SPYDER_REQUIRE_LIGHT_NODE=1
swift test
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
for destination in 'generic/platform=iOS' 'generic/platform=iOS Simulator'; do
    xcodebuild -scheme SpyderIdentityKit -configuration Release -destination "$destination" -derivedDataPath "$WORK/$(echo "$destination" | tr -cd '[:alnum:]')" CODE_SIGNING_ALLOWED=NO build
done
