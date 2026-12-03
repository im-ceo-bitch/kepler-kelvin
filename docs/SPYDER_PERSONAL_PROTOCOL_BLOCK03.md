# Spyder Personal Protocol 1.0 — Block 02 consolidation / Block 03 development candidate

**Test-only candidate, not a production release. Block 02 is consolidated, not fully accepted; Block 03 has started. No live deployment or financial transactions performed.**

## Block 02 hardening

- Both Apple clients now maintain an app-private, device-local Keychain high-water checkpoint for each SPP2 storage locator (sequence and wire SHA-256 only). Reads, edits, repairs and publications check it; an absent head after a prior confirmed head, lower version, same-version different digest, or immediate successor with wrong parent is refused. Keychain errors fail closed. Only authenticated/decrypted, quorum-confirmed data is pinned. Updates are serialized in the application process. The checkpoint is not synced, does not hold the mnemonic, and is not a substitute for on-chain finality. A clean device lacks a checkpoint; a jump of multiple versions does not prove ancestry. A malicious quorum can still withhold or replay data to an unpinned device. No SPP2 wire changes.
- Private diagnostic in the existing storage screen exposes the local version, locator and hash to the user only after unlocking; hides on lock and operation. These are sensitive metadata, not credentials. Do not share publicly.
- Replacement replica: offline `personal_storage/bootstrap.py` verifies two separately acquired identical signed snapshots against a separately trusted hash and inserts into an empty locator only. No HTTP endpoint added; refuses overwrite, mismatching hash, signature, files, or quota. Enables manually replacing a lost replica with sequence >1. Two files do not by themselves establish independent operators or freshness. Stop destination replica first. Existing financial consensus and genesis untouched.
- App-switch privacy shield also covers inactive state. All existing explicit test-only guards retained. No automatic sync or secret migration enabled.

### Operator bootstrap (test data only)

From `kepler-blockchain` checkout, with existing dependencies installed. On the already trusted device, open the storage screen and read the local checkpoint. Acquire the exact encrypted signed wire from two independently trusted surviving replicas over verified TLS (GET `/v1/<locator>/head`), keep files separate, and compare the local checkpoint hash. If any mismatch, stop; do not force a repair. Stop replacement node and use:

```
python personal_storage/bootstrap.py --directory /path/to/replacement --locator LOCATOR --expected-digest SHA256 --first /path/a.spp --second /path/b.spp
```

Restart and read all replicas using the updated client. This does not change the configured origin list automatically. The script refuses to overwrite an existing locator, even when identical. Files remain encrypted but disclose locators/size/version.

## Block 03 — implemented first recovery improvements

Kelvin iOS now exports all local MemoryStore workspaces as `kelvin.personal.memory` v1, including records, conversations, links. The old single-workspace PortableMemory formats remain importable. New bundle avoids duplicated Markdown. 8 MB payload and 128 workspaces maximum; no truncation. An older client cannot read the new multi-workspace bundle, so update both clients before publishing. Export and import run on the store actor. Import validates every workspace, record, conversation, link, identifier collision and protected-value filter before a single encrypted SQLite commit; existing data is never overwritten. Restored record sharing permissions are reset; prior external credentials and execution permissions are not restored. UI calls the new adapter. Existing local memory/iCloud actions unchanged. No claim that the filter detects unknown secrets. Agent state, actual learned executable skills/learning ledgers, runtime jobs, provider tokens, preferences and native Mac Studio memory are not included. Imported memory must be considered untrusted content for model use. A recovery conflict requires manual resolution; no automatic merge. The current manual publish operation still replaces the remote snapshot after explicit confirmation; review full local state before using it.

## Verification in current environment

- 8/8 Python storage tests passed, including existing 3-process HTTP test, persistence, tamper, quota and new replacement bootstrap positive/negative tests.
- KelvinEngine Linux Swift package compiled and 130/130 XCTest tests passed, including multi-workspace import atomicity, protected-value rejection, collision and persistence/consent-reset checks.
- Wallet: 8/8 selected portable tests (Vault v2: 3, onboarding v2: 3, security foundation: 2), static repository integrity passed. These are not iOS runtime tests.
- Changed shared Swift files and iOS app files frontend-parsed. SDK mirrored byte-for-byte. Apple-specific Keychain/SwiftUI/CryptoKit client and new checkpoint XCTest have not been built/run; Xcode unavailable. Rust Cargo not available in PATH; no new Rust consensus changes.
- No physical-device restore or live-network test. Three processes on one host are not decentralized infrastructure.

## Required before production or marking either block accepted

1. Consensus-anchored identity/device/manifest registry with activation rules and historical compatibility; trusted freshness proof and decentralized discovery. Device-specific permissions and real revocation/rotation; no root mnemonic required for ordinary sync. No uncontrolled financial or AI access.
2. Replace test Vault with integrated shared Vault, safe migration, concurrency/merge/deletion policy, background/local-first incremental sync; legacy wallet financial recovery verified without changing addresses.
3. Portable complete Kelvin state including safe inactive skills, agents and preferences; native macOS integration. No restored task execution without explicit fresh approval.
4. Production storage admission/rate limits, retention, independent operators, network discovery, operational funding and durability verification. Actual independent replica deployment required; no guaranteed deletion from backups.
5. Full signed iOS/macOS builds and test devices, native SDK tests, Rust tests, cross-app restore from empty install, independent cryptographic/security review.

## Installation

Cumulative overlays from supplied original repositories, preserving Block 01 and Block 02 changes. Use isolated test checkouts. Do not upload directly to main or a live deployment before reviewing diffs and verifying CI. Installer patterns retained: `console-update*.zip`, `kelvin-update-*.zip`, and exact `spider-update.zip`. No signing, genesis or workflow changes in this increment. Existing applications' production data untouched. This is not a release for real funds or secrets.
