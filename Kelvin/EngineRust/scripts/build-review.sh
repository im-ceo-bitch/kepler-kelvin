#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$(uname -s)" = Darwin ]] || { echo "macOS required for the native helper"; exit 1; }
# Explicit local operation, no deployment, launchd mutation, signing or OpenClaw changes.
cargo test
cargo build --release
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
xcrun swiftc -O scripts/mac-tools.swift -o "$staging/kelvin-mac-tools"
cp target/release/kelvin-engine "$staging/kelvin-engine"
"$staging/kelvin-mac-tools" permissions
base="$HOME/Library/Application Support/Kelvin/Engine"
version="$base/0.3.0"
mkdir -p "$base"
# No overwriting a previous installation or switching existing production clients.
[[ ! -e "$version" ]] || { echo "Review version already exists; verify or remove it manually first."; exit 1; }
mkdir -m 700 "$version"
mkdir -m 700 "$version/bin"
install -m 700 "$staging/kelvin-engine" "$version/bin/kelvin-engine"
install -m 700 "$staging/kelvin-mac-tools" "$version/bin/kelvin-mac-tools"
echo "Installed isolated review engine: $version/bin"
