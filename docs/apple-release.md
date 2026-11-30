# Kelvin internal TestFlight

Upload one cumulative Kelvin update ZIP to the root of main. Wait for **Unpack Kelvin update** to commit its contents and remove the ZIP. Then open **Actions → Deploy Kelvin to TestFlight → Run workflow**, choose main, and optionally enter the marketing version. An empty input uses the version in the Release target.

The shared Kelvin scheme archives the iOS app for iOS 17 or later. The bundle is `com.kelvin.ac`, team `HVT4U96286`, CloudKit container `iCloud.com.kelvin.ac`. The App Store profile also permits `group.com.kelvin.ac`. The app requests the entitlements listed in `Kelvin/KelvinCloud.entitlements`.

GitHub-hosted macOS 26 runners use the image's default stable Xcode. Deploy checks the installed Xcode and iOS SDK before signing. Tests run in a separate job. The archive uses manual signing with the existing Apple Distribution identity and the **Kelvin iOS App Store** profile. The exported IPA is signed for internal TestFlight testing. The workflow verifies the signature, embedded profile, entitlements and versions, then validates and uploads it to App Store Connect.

The workflow maps its increasing GitHub run number and attempt to a three-component build number beginning at 3.1.1. A retry gets a distinct build. When retrying after a newer build has been uploaded for the same version, start a fresh dispatch so the number increases. Other upload tools must coordinate numbering for the same marketing version.

The existing unpacker allows project and app sources to be replaced. Keep release settings, the shared scheme, manifest resource membership, and app identifiers when generating cumulative ZIPs. The unpacker excludes workflows and the ci directory and does not delete omitted project files. Deploy checks the resulting project before signing.

## Repository secrets

| Name | Content |
|---|---|
| BUILD_CERTIFICATE_BASE64 | Base64 PKCS#12 containing the profile's distribution identity |
| P12_PASSWORD | PKCS#12 passphrase |
| BUILD_PROVISION_PROFILE_BASE64 | Base64 of the signed App Store profile |
| ASC_KEY_ID | App Store Connect team API key ID |
| ASC_ISSUER_ID | Team key issuer ID |
| ASC_PRIVATE_KEY_BASE64 | Base64 of the matching private key |

GitHub lists names and update times. The stored values are write-only. Keep the original App Store Connect private key in approved protected storage. A Developer-role key can upload builds. Check the local profile and certificate before renewal. The pair inspected on 2026-11-30 expires on 2027-10-31.
