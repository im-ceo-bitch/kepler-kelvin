# Kelvin Pass Experience 1.0 — Block 10

Status: cumulative **release candidate**, not public-production certification. The baseline is the supplied `kepler-kelvin-main 6.zip` plus the Block 09 cumulative patch. No new application targets, external dependencies, workflows, signing settings, schema migration, or wire format changes were added in this block.

## Hardening

- Both asynchronous document-summary and document-content reads now capture the original authorization epoch and recheck cancellation, active application status, current session, protected-data availability, and workspace before returning. A delayed result from a previous authorized session must not be delivered after lock/unlock.
- Random-byte generation rejects zero, negative and oversized requests before allocation/Apple pointer access. Existing protocol sizes (12, 16, 32 bytes) are unchanged.
- Document session completion rejects an unrepresentable expiry, including floating-point saturation, without entering unlocked state.
- An independently produced synthetic file vector exercises the complete PBKDF2/AES-GCM/HKDF wire contract. Fixed inputs in the fixture are test-only, not used by the encoder. The Swift test verifies both key slots, Unicode password and data, rejection of a changed password, and exact envelope re-encoding.
- The old semantic search static test previously scanned unrelated native import code after the end of the search enum and falsely reported `.secret` usage. Its scope now ends at the next type; all original prohibited tokens are still checked within the actual search code. Other privacy-routing tests remain unchanged.

## Release preflight (no upload)

Run from the repository root:

```bash
bash KelvinTests/verify_kelvin_pass_release.sh --portable-only
```

On a Mac with Xcode 26, iOS 26 SDK, Rust and the existing native build prerequisites:

```bash
bash KelvinTests/verify_kelvin_pass_release.sh --apple-archive
```

The latter reuses the existing unsigned archive script and native Spyder light-node build. It does not sign or distribute the app. Neither command changes existing TestFlight workflows. An unsigned archive success is not proof of valid provisioning or App Store acceptance. Existing GitHub TestFlight workflow still needs to succeed with the project's real signing secrets.

## Mandatory remaining acceptance on Apple

Use synthetic credentials only until security review. For iPhone and iPad, including the oldest supported device and a new installation:

1. Existing three-tab navigation, launch, sign-in and local/offline profile work without regressions. Verify native controls in light/dark themes, VoiceOver, Dynamic Type, RTL, and rotation. Check the original drawer interaction and keyboard.
2. Create one-record and multi-record files from Vault; confirm password/recovery entry and native rendering. Export all supported text cards via Kelvin ID and restore on a second device with no internet. Test empty Vault, large supported backup, legacy `.pass`, conflict reporting, selective imports, tombstones, and repeated import without duplicate records. Existing user data remains intact.
3. Open via Files, iCloud Drive, AirDrop and an attachment from another app. Verify registered icon, UTI, no secrets in system thumbnails, no automatic decrypt/import, rejection of malformed and unsupported files, and correct handling of security-scoped URLs. Renaming a file never changes its encrypted bytes.
4. Wrong password, wrong recovery code, changed tag/header/ciphertext, device lock, workspace switch, logout, interrupted decrypt/import, backgrounding and expiration. Ensure decrypted records, selections and stale results disappear; verify 30-second clipboard expiry and local-only clipboard.
5. Verify Keychain accessibility and rollback using injected errors in a test build; force process termination during import and retry. Existing rollback is best-effort for handled failures, not a crash-atomic multi-record transaction. Confirm private CloudKit sync/conflicts using two physical devices.
6. Use a controlled provider endpoint or network capture to confirm document intents, private record titles/values, KUI and recovery keys never leave the device automatically. Review general AI input paths separately; user-entered text and unsupported natural-language commands require particular attention. Static route tests do not prove every runtime path safe.
7. Profile KDF latency, memory consumption and large document rendering on real hardware. Verify supported language routes; full natural-language recognition is not guaranteed for all 15 UI locales.
8. Independent cryptographic and application security review: parser budgets, key management, error handling, secure random, AEAD/AAD, KDF tuning, offline guessing, storage, clipboard, app snapshots, external document processing and import consistency. Resolve findings and retest before release.

## Known scope gaps

- Apple default profile remains explicit PBKDF2-HMAC-SHA256 (600,000 iterations). Argon2id is tested on Linux, but reviewed source and Apple builds are not yet available. No silent fallback or claim of Argon2id availability on Apple. Do not change wire identifiers.
- No dedicated system Quick Look extension or native macOS target. Adding an extension would require signing and CI mappings; Finder functionality is not delivered by this iOS-only project. System preview must not reveal plaintext; viewer is inside Kelvin.
- Website materials are static English/Russian HTML/CSS under `docs/kelvin-technologies`; no deployment to a live site was made.
- Native Vault supports password, secure-note and API-key cards. Other valid format types remain viewable but are not silently mapped into unsupported Vault records. No images, videos, attachments or AI history/context are embedded in v1. Export is bounded by native snapshot/record limits as well as file size limits.
- No absolute app-exclusive decoding guarantee: another conforming implementation with the correct key can read the document. Public filename and size remain visible, passwords may be guessed offline, Swift in-memory erasure is best effort, and already-pasted content cannot be revoked.
- No independent audit, Apple SDK compilation, signed TestFlight, or physical-device results are claimed from this Linux run.

## Applying the cumulative update

The archive overlays the supplied base with Blocks 01–10 and is compatible with the existing `unpack-kelvin.yml` path policy. Upload only one `kelvin-update-*.zip` at a time. If the live repository has unrelated subsequent edits in any files present in the ZIP, merge those changes first rather than overwriting them. Keep a Git commit/tag of the last known-good release. Test the unpacked commit on the existing TestFlight workflow before App Store distribution.
