# KelvinPassKit — Blocks 01–10

Private binary document format `.kelvinpass`, pre-release. Swift 5.9 package, iOS 16+/macOS 13+ declared for independent engine; Kelvin app targets iOS 26. CryptoKit/CommonCrypto on Apple; OpenSSL and reference libargon2 on Linux. No secret shared app-wide or server dependency. API example (synthetic data only):

```swift
let recovery = try KelvinPassSecurityEngine.generateRecoveryKey()
let authored = try document.withInterface(.standard)
let file = try KelvinPassSecurityEngine.seal(authored, password: password,
    recoveryKey: recovery, kdf: .pbkdf2SHA256)
let authenticated = try KelvinPassSecurityEngine.openForRendering(file, password: password)
let presentation = try KelvinDocumentPresentation(authenticated)
let recovered = try KelvinPassSecurityEngine.recover(file, recoveryKey: recovery)
```

Choose `.argon2id` explicitly when `supportsArgon2id` is true. The current portable profile is explicit PBKDF2 until Apple Argon2 source is available; there is no silent algorithm downgrade. Do not release the new exports publicly before Apple-device acceptance and security review. See Documentation/FORMAT-1.0.md and Documentation/INTEGRATION.md for wire contract, limits, known constraints and next integration steps. Run `swift test` and `swift test -c release` in this folder. On Linux, install OpenSSL development headers and reference libargon2 runtime; Argon2 test skips if absent, not a production acceptance pass.

Block 03 adds `KelvinInterfaceSchema`, `KelvinDocumentPresentation` and `KelvinNativeRenderer` (SwiftUI on Apple). Block 04 connects the renderer and selected-record export to the actual Vault; Block 05 adds document-session lifecycle, protected copy and read-only selection review; Block 06 adds native transfer mapping, additive imports and recovery keys. See Documentation/VAULT-INTEGRATION.md and Documentation/TEST-REPORT-BLOCK-04.md. See Documentation/INTERFACE-1.0.md and Documentation/RENDERER-INTEGRATION.md.

See Documentation/DOCUMENT-EXPERIENCE.md and Documentation/TEST-REPORT-BLOCK-05.md for the viewer policy and acceptance gates.

Block 07 adds on-device document intents and selection. Block 08 adds Kelvin Pass Center, shared recovery entry, account-scoped transfer history and an offline technology page in Kelvin ID. See Documentation/ID-EXPERIENCE.md.

Block 09 registers the custom document type and routes external encrypted documents to the existing protected viewer. Block 10 hardens async authorization and validates independent wire-format fixtures; see Documentation/PRODUCTION-QUALITY.md and TEST-REPORT-BLOCK-10.md. The cumulative update is a release candidate, not an independently audited or Apple-device-verified production release.
