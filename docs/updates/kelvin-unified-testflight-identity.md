# Kelvin — unified iOS and macOS App Store Connect identity
23 December 2026 · baseline aec913772a7c5a246fc2432d95ad69b31da023bd

This update supersedes the candidate Mac bundle identity described in the historical
Unified Platform stage 02 release note. The owner approved one App Store Connect
record for both native targets:
- Apple app ID: 6840878583; bundle ID: com.kelvin.ac.
- iOS target Kelvin and widget com.kelvin.ac.QuickWidgets retain existing profiles,
  signing settings, scheme, entitlements and iOS build reservations.
- macOS target KelvinMac retains its own executable, scheme, sandboxed TestFlight
  archive and Intel destination. Debug/Release use the shared bundle ID.
- macOS build allocation verifies the existing app record, requires its macOS
  platform, ignores iOS builds, and advances above all existing macOS build
  numbers / reservation markers across marketing versions.
- The other two iOS TestFlight workflows now explicitly exclude KelvinMac from
  their signed-target configuration; they validate the shared Mac identity.
- Mac helper and desktop packaging identity checks now match the revised ID.
  An older running app with bundle ID com.kelvin.ac.mac is treated as legacy:
  close it before migrating. No Keychain or sandbox files are deleted or moved.

## Deployment (four files)
1. Upload ONLY kelvin-update-unified-testflight.zip to the root of the existing
   repository on main, wait for Unpack Kelvin update to finish successfully.
2. Replace the three workflow files with their same-named files under
   .github/workflows/: testflight-mac-intel.yml, testflight-intel.yml,
   testflight-apple-silicon.yml. Do not upload the YAMLs to the repository root.
   If any release workflow is running, wait for it to finish first.
   The existing ZIP unpacker deliberately rejects .github contents, so workflow
   replacement must be a separate one-time action. Do not modify unpack-kelvin.yml.
3. In App Store Connect > Apps > Kelvin (Apple ID 6840878583), add the macOS platform
   if it is not already present. Do not create a new app. Match marketing version 1.1
   if preparing the corresponding App Store version. The API key must be able to
   read the app and manage automatic macOS signing/provisioning for the existing
   team. Do not replace the existing iOS profiles or delete certificates.
4. Run a NEW TestFlight Mac Intel workflow from main (not an old run retry),
   with version 1.1 and platform macos. This leaves the already uploaded iOS
   1.1 (52) alone. Use both for subsequent combined releases, ios for iOS only.
5. Confirm the macOS archive, signed archive validation and export succeed, then
   confirm Apple processing and internal tester availability in TestFlight.

Local release checks use actual embedded scripts and simulated Apple/GitHub
responses, not live credentials or Xcode. The sandbox lacks the Apple SDK and
cannot prove actual Apple signing, upload, processing or TestFlight distribution.
Older Mac builds using a different Bundle ID may require a new workstation
pairing and permissions; preserve existing local data before replacing them.
