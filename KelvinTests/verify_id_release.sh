#!/usr/bin/env bash
# A release gate, not an upload or a replacement for signed TestFlight/device QA.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-archive}
if [[ "$mode" != archive && "$mode" != --portable-only ]]; then echo "Usage: bash KelvinTests/verify_id_release.sh [--portable-only]" >&2; exit 2; fi
if [[ "$mode" == archive ]]; then
  command -v xcodebuild >/dev/null 2>&1 || { echo 'Xcode and the iOS SDK are required for this Release archive check.' >&2; exit 1; }
  sdk=$(xcrun --sdk iphoneos --show-sdk-version)
  [[ "${sdk%%.*}" == 26 ]] || { echo 'Select Xcode with the iOS 26 SDK, as in TestFlight CI.' >&2; exit 1; }
fi
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
export PYTHONDONTWRITEBYTECODE=1
core=(Kelvin/Core/Domain.swift Kelvin/Core/Provider.swift Kelvin/Core/MemoryPackage.swift Kelvin/Core/ExecutionDomain.swift)
vault=Kelvin/Sources/KelvinEngine/VaultItem.swift
swiftc -swift-version 5 "${core[@]}" KelvinTests/CoreChecks.swift -o "$build_dir/core"
"$build_dir/core"
for check in KelvinIDTransferChecks LocalVaultSearchChecks PassExperienceChecks PassSecureCardChecks; do
  swiftc -swift-version 5 "${core[@]}" "$vault" "KelvinTests/$check.swift" -o "$build_dir/$check"
  "$build_dir/$check"
done
swiftc -swift-version 5 -I Kelvin/Sources/CSQLite "${core[@]}" Kelvin/Sources/KelvinEngine/{Store,EncryptedMemoryDatabase,VaultItem}.swift KelvinTests/PassOfflineStoreChecks.swift -o "$build_dir/offline"
"$build_dir/offline"
python3 -m unittest discover -s KelvinTests -p test_storage_recovery.py -v
node --test backend/tests/identity.test.mjs
swift test --package-path Kelvin/NativeComposerKit --scratch-path "$build_dir/composer"
for suite in test_id_editorial test_id_transfer_crypto test_kelvin_id_wallet test_legal_acceptance test_pass_secure_polish test_localization_resources test_localization_merge test_login_language test_icloud_upload; do
  python3 -m unittest discover -s KelvinTests -p "$suite.py" -v
done
if [[ "$mode" == --portable-only ]]; then
  echo 'Portable checks completed; no iOS archive was built.'
  exit 0
fi
# Use the same native dependency requirement as TestFlight Apple Silicon and Intel.
bash Kelvin/SpyderIdentityKit/Scripts/build-light-node.sh
export SPYDER_REQUIRE_LIGHT_NODE=1
xcodebuild -project Kelvin.xcodeproj -scheme Kelvin -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$build_dir/DerivedData" \
  -archivePath "$build_dir/Kelvin.xcarchive" -showBuildTimingSummary \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO archive
app="$build_dir/Kelvin.xcarchive/Products/Applications/Kelvin.app"
test -d "$app" && test -f "$app/PrivacyInfo.xcprivacy"
python3 ci/verify-orientations.py "$app/Info.plist"
echo 'Unsigned Release archive passed. Signed TestFlight and iPhone tests are still required.'
