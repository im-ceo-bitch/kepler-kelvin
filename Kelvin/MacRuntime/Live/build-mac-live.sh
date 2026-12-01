#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS 14+ and Xcode command line tools required' >&2; exit 1; }
cd "$(dirname "$0")"
arch="$(uname -m)"
case "$arch" in x86_64|arm64) ;; *) exit 1;; esac
app="$PWD/build/Kelvin Live Acceptance.app"
mkdir -p "$app/Contents/MacOS"
flags=()
if [[ "${1:-}" == --voice-only ]]; then flags=(-D KELVIN_VOICE_ONLY); fi
echo "Building native $arch Debug acceptance app (unoptimized, one compiler job)."
/usr/bin/xcrun swiftc -swift-version 5 -D DEBUG -target "$arch-apple-macosx14.0" -Onone -j 1 "${flags[@]+${flags[@]}}" \
 ../../Sources/KelvinEngine/NekoWire.swift ../../Sources/KelvinEngine/NekoLocalConnection.swift \
 ../../Sources/KelvinEngine/NekoPresence.swift ../../Sources/KelvinEngine/NekoAppleVoice.swift \
 ../../App/KelvinForma.swift ../../App/KelvinLiveAcceptance.swift ../Native/LocalChatBridge.swift MacLiveAcceptance.swift \
 -o "$app/Contents/MacOS/KelvinLiveAcceptance"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ac.kelvin.live-acceptance</string>
<key>CFBundleExecutable</key><string>KelvinLiveAcceptance</string>
<key>CFBundleName</key><string>Kelvin Live Acceptance</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSMicrophoneUsageDescription</key><string>Live conversation after explicit authorization.</string>
<key>NSCameraUsageDescription</key><string>Live camera frames only after explicit authorization.</string>
</dict></plist>
PLIST
if [[ "${1:-}" == --voice-only ]]; then
 /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier ac.kelvin.live-voice-test' "$app/Contents/Info.plist"
 /usr/libexec/PlistBuddy -c 'Delete :NSCameraUsageDescription' "$app/Contents/Info.plist"
fi
/usr/bin/codesign --force --sign - "$app"
/usr/bin/lipo -archs "$app/Contents/MacOS/KelvinLiveAcceptance"
printf '%s\n' "$app"
