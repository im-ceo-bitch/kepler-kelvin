#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$(uname -s)" = Darwin ]] || { echo "macOS required for the native helper"; exit 1; }
# Explicit local operation, no deployment, launchd mutation, signing or OpenClaw changes.
python3 -B -m unittest discover -s operator/tests -p "test_*.py"
python3 -B -m unittest discover -s migration/tests -p "test_*.py"
cargo test
cargo build --release
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
xcrun swiftc -O scripts/mac-tools.swift -o "$staging/kelvin-mac-tools"
cp target/release/kelvin-engine "$staging/kelvin-engine"
"$staging/kelvin-mac-tools" permissions
base="$HOME/Library/Application Support/Kelvin/Engine"
version="$base/1.0.0"
mkdir -p "$base"
# No overwriting a previous installation or switching existing production clients.
[[ ! -e "$version" ]] || { echo "Review version already exists; verify or remove it manually first."; exit 1; }
install_stage="$(mktemp -d "$base/.install-1.0.0.XXXXXX")"
trap 'rm -rf "$staging" "$install_stage"' EXIT
mkdir -m 700 "$install_stage/bin"
install -m 700 "$staging/kelvin-engine" "$install_stage/bin/kelvin-engine"
install -m 700 "$staging/kelvin-mac-tools" "$install_stage/bin/kelvin-mac-tools"
mkdir -m 700 "$install_stage/bin/operator"
for module in operator/kelvin_*.py; do install -m 600 "$module" "$install_stage/bin/operator/$(basename "$module")"; done
mkdir -m 700 "$install_stage/bin/migration"
for module in migration/*.py; do install -m 600 "$module" "$install_stage/bin/migration/$(basename "$module")"; done
# Atomic rename, not a recursive copy into an existing release.
python3 - "$install_stage" "$version" <<'INSTALL'
import os,sys
src,dst=sys.argv[1:]
if os.path.lexists(dst):raise SystemExit("Release already exists")
os.rename(src,dst)
INSTALL
echo "Installed isolated release candidate: $version/bin"
