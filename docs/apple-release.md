# Kelvin — Apple platform release configuration

Verified 2026-11-30 against the Apple Developer portal (team HVT4U96286, Aziz Kodirov).

## Identifiers

| Purpose | Identifier | Portal ID |
|---|---|---|
| Main app (iOS, iPadOS, macOS, tvOS, watchOS, visionOS — universal) | `com.kelvin.ac` | 635SSZ9H25 |
| Apple Watch app | `com.kelvin.ac.watchkitapp` | RX45RLNTQV |
| Kelvin Core (macOS) | `com.kelvin.ac.core` | DR358AX937 |
| Widgets | `com.kelvin.ac.widgets` | 8G86DF6M79 |
| AutoFill credential provider | `com.kelvin.ac.autofill` | 3NPU3CU5AQ |
| Share extension | `com.kelvin.ac.share` | M79M88RBHH |
| Safari extension | `com.kelvin.ac.safari` | LSDZWG6WYJ |
| Notification service | `com.kelvin.ac.notification` | R638UVNHHR |
| File provider | `com.kelvin.ac.fileprovider` | 225B6V2VD4 |
| SiriKit / App Intents extension | `com.kelvin.ac.intents` | 6F83QKW364 |
| iCloud container | `iCloud.com.kelvin.ac` | A5X8XHYF82 |
| App Group | `group.com.kelvin.ac` | YL5TGY3Y77 |

`com.kepler.kelvin` is obsolete and was never registered. Extension App IDs have App Groups enabled but no group assigned yet; assign `group.com.kelvin.ac` (and any other capability) when the corresponding target is created. Provisioning profiles exist only for targets that exist.

App Store Connect record: **kelvin.ac** (the name "Kelvin" is already taken on the App Store), Apple ID 6840878583, SKU `KELVIN-001`, primary language English (U.S.), platforms iOS + macOS + tvOS (Universal Purchase via the single bundle ID; watchOS ships inside the iOS app).

## Capabilities enabled on `com.kelvin.ac` (Developer Portal)

Sign In with Apple (primary App ID), iCloud (CloudKit), App Groups, Associated Domains, AutoFill Credential Provider, Data Protection (**Protected Unless Open**, so background agent work keeps access to open files while locked), App Attest, Push Notifications, Time Sensitive Notifications, Communication Notifications, Siri, HealthKit, HomeKit, WeatherKit (capability + App Service), Journaling Suggestions, Shared with You, Group Activities, Messages Collaboration, NFC Tag Reading, Access Wi-Fi Information, Multipath, Matter Allow Setup Payload, Sensitive Content Analysis, Increased Memory Limit, Extended Virtual Addressing, Sustained Execution, Background GPU Access, Background Inference, In-App Purchase (always on), User Management (tvOS).

Enabling a capability on the App ID only allows it. A target gets an entitlement only when it is listed in that target's `.entitlements` file.

## Current build entitlements (`Kelvin/KelvinCloud.entitlements`)

Only what the current code uses:

- `com.apple.developer.applesignin` = Default
- `com.apple.developer.icloud-container-identifiers` = `iCloud.com.kelvin.ac`
- `com.apple.developer.icloud-services` = CloudKit (code path enabled with `KELVIN_ICLOUD`)

Add each further entitlement together with the code that uses it.

## Not Developer Portal capabilities (configured in Xcode / Info.plist)

| Feature | Where |
|---|---|
| Keychain Sharing | Xcode entitlement `keychain-access-groups` (`$(AppIdentifierPrefix)com.kelvin.ac`); no portal switch |
| Background Modes | Info.plist `UIBackgroundModes` (audio, fetch, processing, remote-notification as needed) + `BGTaskSchedulerPermittedIdentifiers` |
| App Intents / Shortcuts | AppIntents framework; no entitlement (Siri entitlement only for SiriKit intents) |
| Live Activities | Info.plist `NSSupportsLiveActivities` + widget extension |
| Widgets | WidgetKit extension target `com.kelvin.ac.widgets` |
| StoreKit | Framework; uses the In-App Purchase capability; products configured in App Store Connect |
| iCloud Documents / Key-value storage | Same iCloud capability; add `CloudDocuments` to `icloud-services` and `com.apple.developer.ubiquity-kvstore-identifier` when used |
| Privacy permissions | Info.plist usage strings (microphone, speech, contacts, reminders, Face ID present today; HealthKit, HomeKit, NFC, location strings required before those APIs are used) |

## Capabilities that need Apple approval or special handling (not enabled)

Request via Certificates, Identifiers & Profiles → Identifiers → com.kelvin.ac → Capability Requests, only when the feature is implemented: Critical Messaging, Family Controls (distribution), Default Messaging/Calling/Navigation/Translation App, Push to Talk, Network Extensions with special providers, Increased Debugging Memory Limit, DriverKit families, Endpoint Security, Media Device Discovery, Wi-Fi Aware, Hotspot-related entitlements. HealthKit, HomeKit, Journaling Suggestions and Sensitive Content Analysis are self-service on the App ID but are reviewed at App Review against actual use.

## Signing

- Automatic signing, `DEVELOPMENT_TEAM = HVT4U96286`.
- Existing certificates are reused; none were created or revoked. Apple Distribution `L8T6PP656Q` (expires 2027-10-31) has its private key on the owner's Mac.
- App Store profile `Kelvin iOS App Store` (8GWV2HGSTW, expires 2027-10-31) exists for manual signing. CI uses automatic signing with an App Store Connect API key (`-allowProvisioningUpdates`), which creates cloud-managed signing assets as needed.

## CI (`.github/workflows/ios-testflight.yml`)

Manual `workflow_dispatch`, plus unsigned checks on pull requests. Required repository secrets for signing/upload: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64` (base64 of the `.p8`; Admin or App Manager role key). Upload uses `ci/ExportOptions-AppStore.plist` (`app-store-connect`, `testFlightInternalTestingOnly`).

## Kelvin Core for macOS outside the Mac App Store (future)

- **Developer ID Application** certificate signs the app and helpers; **Developer ID Installer** signs `.pkg` installers. Only the Account Holder can create them; none exist yet (a Mac Installer Distribution certificate exists, which is for the Mac App Store, not Developer ID).
- Hardened Runtime is required for notarization; add only the runtime exceptions Core actually needs (for example `com.apple.security.cs.allow-jit` for local inference runtimes).
- Notarize with `xcrun notarytool submit <zip|dmg|pkg> --keychain-profile <profile> --wait` (or the same App Store Connect API key), then `xcrun stapler staple`.
- Use a separate Developer ID provisioning profile only if Core uses capabilities that need one (iCloud, Push, App Groups); App Groups on macOS use the team-prefixed form or `group.com.kelvin.ac` with the profile.
