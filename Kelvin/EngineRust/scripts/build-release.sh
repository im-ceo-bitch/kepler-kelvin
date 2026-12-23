#!/bin/bash
set -euo pipefail
umask 077
[[ "$(uname -s)" = Darwin ]] || { echo "macOS required"; exit 1; }
[[ "$(id -u)" != 0 ]] || { echo "Run as the signed-in owner"; exit 1; }
here="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$here/../.." && pwd)"
base="$HOME/Library/Application Support/Kelvin/Releases"
dest="$base/1.0.0"
[[ ! -e "$dest" ]] || { echo "Release exists; do not overwrite"; exit 1; }
mkdir -p "$base"
stage="$(mktemp -d "$base/.build-1.0.0.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
# No automatic signing override, no upload, no install into /Applications.
# Existing Apple signing identity and permissions must be reviewed locally.
xcodebuild -project "$repo/Kelvin.xcodeproj" -scheme KelvinMac -configuration Release -derivedDataPath "$stage/derived" build
app="$stage/derived/Build/Products/Release/KelvinMac.app"
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/codesign -dv --verbose=4 "$app" 2>"$stage/signing.txt"
grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' "$stage/signing.txt" || { echo "Stable Apple signing identity required"; exit 1; }
mkdir -m700 "$stage/release"
/usr/bin/ditto "$app" "$stage/release/KelvinMac.app"
bash "$here/scripts/build-review.sh"
python3 - "$stage/release" "$dest" <<'INSTALL'
import os,sys
src,dst=sys.argv[1:]
if os.path.lexists(dst):raise SystemExit("Release already exists")
os.rename(src,dst)
INSTALL
echo "Signed local release candidate: $dest/KelvinMac.app"
echo "No legacy services or live publishers changed."
