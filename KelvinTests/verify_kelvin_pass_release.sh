#!/usr/bin/env bash
# Non-deploying verification. Existing TestFlight workflows and signing are untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:---portable-only}
case "$mode" in --portable-only|--apple-archive) ;; *) echo 'Usage: bash KelvinTests/verify_kelvin_pass_release.sh [--portable-only|--apple-archive]' >&2; exit 2;; esac
if [[ "$mode" == --apple-archive ]]; then
  command -v xcodebuild >/dev/null || { echo 'Apple SDK/Xcode required' >&2; exit 1; }
  sdk=$(xcrun --sdk iphoneos --show-sdk-version)
  [[ "${sdk%%.*}" == 26 ]] || { echo 'Select the same iOS 26 SDK as TestFlight CI' >&2; exit 1; }
fi
export PYTHONDONTWRITEBYTECODE=1
swift test --package-path Kelvin/KelvinPassKit --jobs 4
swift test --package-path Kelvin/RichResponses --jobs 4
swift test --package-path Kelvin/KelvinPassKit -c release --jobs 4
bash KelvinTests/run-native-transfer-checks.sh debug
bash KelvinTests/run-native-transfer-checks.sh release
# Verify current encrypted conversation catalog and drawer gesture policy as well.
nav_build=$(mktemp -d)
trap 'rm -rf "$nav_build"' EXIT
swiftc -swift-version 5 -I Kelvin/Sources/CSQLite \
  Kelvin/Core/{Domain,Provider,MemoryPackage,ExecutionDomain}.swift \
  Kelvin/Sources/KelvinEngine/{Store,EncryptedMemoryDatabase,VaultItem}.swift \
  Kelvin/App/KelvinDrawerPhysics.swift KelvinTests/PassIntelligentNavigationChecks.swift \
  -o "$nav_build/navigation-checks"
"$nav_build/navigation-checks"
python3 -m unittest discover -s KelvinTests -p 'test_*.py' -v
python3 ci/verify-orientations.py Kelvin/Info.plist
plutil -lint -- Kelvin.xcodeproj/project.pbxproj Kelvin/Info.plist Kelvin/KelvinCloud.entitlements Kelvin/PrivacyInfo.xcprivacy
if [[ "$mode" == --apple-archive ]]; then
  # Reuse the existing, non-deploying archive path, including Spyder native dependency preparation.
  bash KelvinTests/verify_id_release.sh archive
  echo 'Unsigned archive complete. Signed TestFlight, device acceptance and security review remain required.'
else
  echo 'Portable checks complete. No iOS build, signing or upload performed.'
fi
