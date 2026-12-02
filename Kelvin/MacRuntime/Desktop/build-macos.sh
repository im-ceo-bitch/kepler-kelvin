#!/bin/bash
# Build only the separate desktop client. Does not touch the iOS target or existing runtime.
set -euo pipefail
umask 077
[[ "$(uname -s)" == Darwin ]] || { echo 'Run on macOS with Xcode or matching Command Line Tools.' >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ARCH="${1:-$(uname -m)}"
case "$ARCH" in x86_64|arm64|universal) ;; *) echo 'Usage: bash build-macos.sh [x86_64|arm64|universal] [output directory]' >&2; exit 1;; esac
OUT="${2:-$HOME/Library/Application Support/Kelvin/DesktopBuilds/$(date +%Y%m%d-%H%M%S)-$ARCH}"
[[ ! -e "$OUT" && ! -L "$OUT" ]] || { echo 'Choose a fresh output directory.' >&2; exit 1; }
mkdir -p "$OUT"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kelvin-desktop.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Kelvin.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Build using the current toolchain; no dependency downloads or Xcode changes.
/usr/bin/xcrun swift --version
build_arch() {
    local architecture="$1" scratch="$WORK/swift-$1" bin
    /usr/bin/xcrun swift build --package-path "$HERE" --scratch-path "$scratch" -c release --arch "$architecture" --product KelvinDesktop --jobs 2 >&2
    bin="$(/usr/bin/xcrun swift build --package-path "$HERE" --scratch-path "$scratch" -c release --arch "$architecture" --show-bin-path)"
    test -x "$bin/KelvinDesktop"
    cp "$bin/KelvinDesktop" "$WORK/KelvinDesktop-$architecture"
}
if [[ "$ARCH" == universal ]]; then
    build_arch x86_64; build_arch arm64
    /usr/bin/lipo -create "$WORK/KelvinDesktop-x86_64" "$WORK/KelvinDesktop-arm64" -output "$APP/Contents/MacOS/KelvinDesktop"
else
    build_arch "$ARCH"; cp "$WORK/KelvinDesktop-$ARCH" "$APP/Contents/MacOS/KelvinDesktop"
fi
chmod 755 "$APP/Contents/MacOS/KelvinDesktop"
# Reuse Kelvin's existing logo artwork if present; generate a native iconset locally.
ICON="$HERE/../../App/Assets.xcassets/KelvinBlack.appiconset/Black.png"
if [[ -f "$ICON" ]]; then
    mkdir -p "$WORK/Kelvin.iconset"
    for n in 16 32 128 256 512; do
        /usr/bin/sips -z "$n" "$n" "$ICON" --out "$WORK/Kelvin.iconset/icon_${n}x${n}.png" >/dev/null
        /usr/bin/sips -z "$((n*2))" "$((n*2))" "$ICON" --out "$WORK/Kelvin.iconset/icon_${n}x${n}@2x.png" >/dev/null
    done
    /usr/bin/iconutil -c icns "$WORK/Kelvin.iconset" -o "$APP/Contents/Resources/Kelvin.icns"
fi
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --strict --verbose=2 "$APP"
/usr/bin/lipo -archs "$APP/Contents/MacOS/KelvinDesktop"
/usr/bin/ditto "$APP" "$OUT/Kelvin.app"
/usr/bin/codesign --verify --strict "$OUT/Kelvin.app"
if [[ "${KELVIN_CREATE_DMG:-0}" == 1 ]]; then
    /usr/bin/hdiutil create -volname Kelvin -srcfolder "$OUT/Kelvin.app" -format UDZO -ov "$OUT/Kelvin.dmg"
fi
printf 'Local build: %s\n' "$OUT/Kelvin.app"
