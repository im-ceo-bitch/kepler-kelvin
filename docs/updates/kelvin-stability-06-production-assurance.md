# Kelvin Stability & Architecture 1.0 — Block 06: Production Assurance

## Installation

1. Upload **only** `kelvin-update-06-production-assurance.zip` to the repository root; it is cumulative relative to `kepler-kelvin-main.zip` (Blocks 01–06). Wait for the existing Unpack Kelvin update workflow to finish, and verify the ZIP is removed. Do not upload multiple pending update ZIPs.
2. Separately replace `.github/workflows/testflight-apple-silicon.yml` and `.github/workflows/testflight-intel.yml` with the two reviewed files delivered alongside this update. The existing unpacker deliberately rejects `.github` and `ci` entries. Do not weaken it. The second archive is for manual extraction only, not the automatic unpacker.
3. If Blocks 02 and 04 have not been deployed, back up the server database and run the existing Deploy Kelvin Backend workflow so migrations 0008 and 0009 are applied. Block 06 adds no migration.
4. Run the normal TestFlight workflow from main. No signing identity, Bundle ID, version reservation, upload mode, or deployment target changed. The added quality gate must succeed before signing material is installed or an archive is uploaded. The job timeout is raised to 180 minutes to accommodate the tests. A failure or timeout is a blocker, not a reason to bypass the gate.

## Automated assurance

- `python3 KelvinTests/verify_production.py --portable` is non-deploying. Requires Swift, Python 3, Node 22, Clang and SQLite; on Linux the crypto fixtures also require OpenSSL. On Apple use `--apple-runner` with the iOS 26 SDK selected and the native Light Node built. In the TestFlight workflows the gate runs after building the Light Node so real native bridge tests can be included. No signing or production credentials are needed by the gate.
- The gate runs Node Backend tests (including ordered migrations and a local 24-write CAS contention test), the Python identity service suite, strict discovery of all client Python tests, standalone Swift runtime programs, package tests (KelvinPassKit debug and release, NativeComposerKit, SpyderIdentityKit), native transfer checks in debug and release, Swift parsing and plist/orientation checks. Apple-specific tests are conditional on actual SDK/framework availability; the Linux run does not exercise those paths. The crypto suite already explicitly skips the Argon2 vector when a reviewed provider is unavailable; this is not a passing test of Argon2 on that platform. Review this capability before claiming Argon2 support.
- Client discovery refuses a reduced test inventory, skipped cases or failures. Each process must exit successfully; timeouts are failures. Existing unit suites and signed archive identity/entitlement validation remain in place. Python, Node, and Swift tests use fixtures, not production accounts. SQLite and D1-compatible fixtures do not establish real D1 performance or horizontal scaling.
- Fixed OSLog event codes `operation_failed` and `storage_open_failed` give local diagnostics at existing error boundaries. No error text, secret, account identifier, path, URL, document or chat content is passed to the logger. No new telemetry, analytics service, or upload of logs is introduced. This is not a comprehensive crash reporting system.

## Device acceptance — required before public release (not yet verified)

Record the commit, app build number, iOS version, device model, expected/actual result, and pass/fail for each item. Use synthetic secrets and two test accounts; do not record credentials or sensitive screens in diagnostics.

- Install clean and upgrade from the last released build; verify older encrypted records, categories, documents, Wallet and conversation history survive. Confirm error recovery does not overwrite a working vault.
- Create/edit/delete/import/export `.kelvinpass` records; wrong password, wrong recovery key, malformed archive, duplicate imports, cancellation and low disk space must preserve existing data. Check Face ID denial/cancel, device lock, App Switcher preview, and session expiration/logout when offline. Check reinstall and recovery behavior with a test account, not real user secrets.
- Two devices: start from one synced state, edit different entries, then edit the same entry. Test conflict resolution, deletes, offline queue, force quit during sync, reconnect and repeat. Verify account isolation and no silent record loss. CloudKit and live D1 must be tested separately.
- iPhone 11-class and newer devices: use Instruments for cold launch, main-thread hangs, RAM peak, energy and scrolling while opening large attachments; verify cleanup after force quit. Measure baseline and updated build with identical fixture data. Verify navigation tab and drawer gestures, accessibility, localization, and background/foreground transitions.
- Confirm the signed Release archive passes existing code signing/entitlement checks; inspect App Store privacy declarations against actual cloud/AI data flows. Perform independent security review before public claims of comprehensive protection.

## Open risks from previous blocks

This is the sixth update, not production certification. Full state-store separation, refresh-token rotation, guaranteed memory zeroization, complete portable disaster recovery of all vault contents, end-to-end encryption of normal cloud memory, larger cloud quotas, persistent disk-backed sync queues, and streaming encrypted Vault document containers remain open. The automatic gate cannot prove live CloudKit, Face ID, Keychain, Apple UI, device crash rate, provider availability or security against all threats. Do not describe ordinary server-decryptable memory as E2EE. Record all remaining risks and make a release decision after physical-device and security QA.
