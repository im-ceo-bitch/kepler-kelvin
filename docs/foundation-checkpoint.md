# Foundation 01 / 03 — development checkpoint

This snapshot is not a release or uploadable ZIP. It is based on the supplied kelvin-update-001.zip, not the current GitHub checkout. The former 15 release milestones are internal work items only; the governing release plan is three large blocks: Foundation, Intelligence, Independence.

## Implemented in source
- SwiftUI shell (11 navigation routes), initial setup, profile and infrastructure preference, dark/light/system appearance, existing sphere and shared composer.
- Conversations: independent local sessions scoped by workspace, search, pin, archive, delete, textual attachments, SSE API adapters for OpenAI, Anthropic and Gemini, manual provider/model choice, cancellation and incomplete-response status. One simultaneous generation in this checkpoint.
- Local memory: migration, atomic protected storage, opt-in per-record context sharing and per-request disclosure, editing, search, revision history, workspace isolation. Bounded recent history and keyword retrieval. No secrets are intentionally included from Vault. User-entered chat/memory/attachment text is still transmitted if they approve a request; it can contain sensitive data.
- Portable .kelvin ZIP (stored entries only) with manifest, JSON and Markdown README. CRC and schema/size/scope validation, import confirmation, imported sharing grants disabled. Plain export is unencrypted; protect the exported file. iCloud Drive export is possible. CloudKit private snapshot upload/download is implemented as explicit user-initiated operations, with conflict detection; not automatic background or merge sync. No Vault sync.
- Keychain ThisDeviceOnly for provider and control-plane session keys; generic credential Vault uses passcode-set device-only keychain ACL requiring user presence, plus UI authentication. Official Apple sign-in for cloud account. Direct browser credential injection belongs to Block 02. Secret view screenshot protection is not guaranteed.
- Cloudflare worker (separate repo) with Apple JWT signature/issuer/audience/expiry/nonce validation, single-use challenges, hashed session tokens, per-account device records, revoke/delete endpoints. No memory/model proxy or files. Client has an account sheet gated on a build-time trusted HTTPS endpoint. Production deployment not performed.
- Workflow templates: guarded unpack, portable checks and unsigned simulator build before committing, separate CI and manual TestFlight pipeline; must be installed as separate workflow files because the original unpacker blocks .github/ paths.

## Validation completed in Linux
- Swift frontend parse of all 14 app source files (not Apple SDK typecheck).
- Portable Swift compilation and execution: 30 checks (migration, isolation, archive and corruption, request construction, stream decoding).
- Property list/project syntax and exact Swift file-reference inventory.
- Backend: 18 Node tests including synthetic RSA identity validation and SQLite-backed account separation and revocation. D1 live integration not tested.
- YAML and bash syntax validation. Original and modified unpack logic still requires real CI testing.

## Release blockers / scope gaps
1. Compile and launch with real Xcode/iOS SDK, run simulator tests and verify all 11 routes and data migration on actual iPhone 11 and 13 mini. There is no Xcode on Linux. UI accessibility, sizing, system sheets and actual animations are unverified.
2. Run real authenticated API requests for each provider with user-owned test keys; verify SSE and cancellation. No actual model calls made.
3. Configure confirmed bundle ID, Apple Developer Team, App Store Connect record, Sign in with Apple and CloudKit entitlements. Provision container `iCloud.com.kelvin.ac` (registered 2026-11-30, bundle ID com.kelvin.ac confirmed); set `CODE_SIGN_ENTITLEMENTS=Kelvin/KelvinCloud.entitlements` and `KELVIN_ICLOUD` compilation condition together. Verify CloudKit private schema in development and production, implement automatic opt-in sync/deletion semantics and conflict recovery before claiming full synchronization. Snapshot transfer alone is not full sync.
4. Implement encrypted portable export, fuller trust policy/audit management, verify Vault on device including keychain ACL, app lifecycle and denial handling. Generic credentials are manually managed, not an automatic login engine. No full external OAuth beyond Apple sign-in. Complete workspace editing, localization, richer attachment handling, provider fallback policy as applicable; do not claim these are complete.
5. Deploy backend with D1 and dedicated trusted domain; configure public endpoint rate limiting, operational retention and actual Apple token integration. Confirm credentials not logged. Test Cloudflare worker/D1 in real environment and verify app account flow. The development code is not a security audit.
6. Install and verify workflows in actual repo. For TestFlight, set protected environment, team ID and ASC credentials; ensure signing and provisioning and App Store record. Confirm archive/upload and build processing; no TestFlight result yet. No release ZIP until implementation gaps are closed and available checks completed.

## Deliberate future-block shells
Voice, intelligent browser, autonomous tasks, automatic discovery, OpenClaw computer/VPS pairing and professional integrations belong to Blocks 02/03. Their screens do not claim to perform these actions now.
