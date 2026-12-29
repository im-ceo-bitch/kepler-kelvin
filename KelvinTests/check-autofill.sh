#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 KelvinTests/test_device_logins.py
python3 KelvinTests/test_autofill_transactions.py
python3 KelvinTests/test_passkey_registration.py
python3 KelvinTests/test_login_management.py
python3 KelvinTests/test_provider_lifecycle.py
python3 KelvinTests/test_provider_accessibility.py
python3 KelvinTests/test_provider_configuration.py
python3 KelvinTests/test_vault_id05.py
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
python3 -c 'import sys
if tuple(map(int, sys.argv[1].split(".")[:2])) < (26,2):
    sys.exit("Install Xcode with iOS SDK 26.2 or newer")' "$sdk"
xcrun --sdk iphoneos swiftc -target arm64-apple-ios26.0 -swift-version 5 -application-extension -D KELVIN_PROVIDER -typecheck Kelvin/AutoFill/*.swift
for suite in LoginChecks PasskeyChecks; do
    xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx26.0" -swift-version 5 -D KELVIN_PROVIDER \
        Kelvin/AutoFill/{DeviceLogins,Passkey,PasskeyBackup}.swift "KelvinTests/$suite.swift" -o "$tmp/$suite"
    "$tmp/$suite"
done
if [[ "${1:-}" == "--checks-only" ]]; then exit 0; fi
xcodebuild -project Kelvin.xcodeproj -scheme Kelvin -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath "$tmp/derived" CODE_SIGNING_ALLOWED=NO build
test -d "$tmp/derived/Build/Products/Debug-iphonesimulator/Kelvin.app/PlugIns/KelvinAutoFill.appex"
