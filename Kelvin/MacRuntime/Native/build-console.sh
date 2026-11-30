#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS required' >&2; exit 1; }
cd "$(dirname "$0")"
APP="$PWD/build/Kelvin Local Console.app"
mkdir -p "$APP/Contents/MacOS"
/usr/bin/xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -O LocalChatBridge.swift LocalConsole.swift -o "$APP/Contents/MacOS/KelvinLocalConsole"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ac.kelvin.local-console</string>
<key>CFBundleExecutable</key><string>KelvinLocalConsole</string>
<key>CFBundleName</key><string>Kelvin Local Console</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSMicrophoneUsageDescription</key><string>Local voice commands for Kelvin.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>On-device speech recognition only; command is reviewed before execution.</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - "$APP"
printf '%s\n' "$APP"
