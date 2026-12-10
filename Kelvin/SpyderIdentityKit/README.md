# SpyderIdentityKit 0.2.0 — Identity Light Node / devnet candidate

Independent Swift package, iOS 17+ / macOS 14+. Derived from the supplied Spyder Wallet and Spyder Chain, not a new identity system. No wallet, balance, SPD, transaction or arbitrary signing API is exposed. The Rust verifier reuses internal chain code (which includes financial consensus types); its FFI has no balance query. No validator secrets or service tokens included.

## Installation
1. On macOS with Xcode, Rust and rustup, run `bash Scripts/build-light-node.sh` from this package. It runs Rust FFI tests and generates `LightNode/SpyderIdentityLightFFI.xcframework` for iOS arm64, iOS simulator arm64/x86_64, macOS arm64/x86_64. The archive contains **source**, not a precompiled binary. Rust build needs network access for dependencies and targets.
2. Xcode → Add Package Dependencies → Add Local → `Components/SpyderIdentityKit`. Link `SpyderIdentityKit`. SwiftPM loads the local binary when it exists. Without it, the package exposes portable wire types and Apple local credential operations, but no Light Client API. Reload package resolution after creating the binary.
3. Add `NSFaceIDUsageDescription` to the host Info.plist; set signing/provisioning as usual. No shared Keychain group is required.
4. Obtain the independently authenticated network configuration from the names-network operator. Bundle it read-only in the host app. **Do not use a financial devnet genesis, a peer-provided config, or test vectors as real pins.**

## Configuration
`IdentityLightConfiguration.loadTrusted(_:)` expects JSON with `anchor` (`chain_id`, `genesis_hash`, `validator_set_hash`), `validators` (`chain_id`, `genesis_hash`, `members` containing `public_key`, `power`), `proof_origins` (HTTPS origin URLs), `identity_submit_origin` (optional member of proof_origins), `max_age_ms` (1..120000), `max_future_ms` (0..30000), `minimum_height`. Only `spider-names-devnet-1` is enabled by the current account-setup FFI. A fresh install needs a verified genesis replay with minimum_height=0, or an optional `bootstrap_checkpoint` containing the complete checkpoint record from an independently authenticated app configuration. The checkpoint is an operator trust assumption, not a peer proof. Its anchor and minimum height are checked and the Rust verifier validates pinned validators and checkpoint structure before protected storage. Never download this configuration from an untrusted proof origin. Existing local checkpoints are never replaced by the bootstrap. The operator must expose the existing identity proof and submission routes over HTTPS; the private lab bearer token must never be put into the app. No live service is configured by this archive.

## Host integration
```swift
import SpyderIdentityKit

let store = try SpyderDeviceStore(role: .kelvin, namespace: "com.kelvin.ac")
let config = try IdentityLightConfiguration.loadTrusted(bundledNetworkData)
let light = try SpyderIdentityLightClient(configuration: config)
let network = try config.network

// Create: show the phrase once and require confirmation before enrollment.
// Restore: accept an existing Wallet v1 24-word phrase, only in a native secure flow.
// Do not send the phrase to AI, Cloudflare, logs, analytics or a WebView.
let phrase = try SpyderIdentity.generatePhrase()
// After explicit user confirmation:
let cert = try await store.enroll(phrase: phrase)
let controller = try SpyderIdentity.controllerID(phrase)
let setup = try await light.setup(identity: cert.identityID, device: cert.deviceID,
                                  role: .kelvin, controller: controller)
// For a pending setup mutation only, after displaying exactly what is being authorized:
if setup.payload != nil {
    let operation = try await store.signSetup(setup, phrase: phrase, network: network)
    let receipt = try await light.submit(operation) // queued, NOT finalized
    // Show pending and poll setup again after consensus; do not automatically retry POST.
}
// Repeat setup for the next operation (register, enroll, optional first name claim).
// Only after active enrollment, and after disposing of the phrase in host state:
let verified = try await light.verifyDevice(identity: cert.identityID, device: cert.deviceID)
// service implements SpyderSessionService (your own backend, see Docs/Server-contract.md).
let session = try await store.signIn(service: service, network: network,
                                    audience: "kelvin", expectedIdentity: cert.identityID,
                                    verifiedDevice: verified)
```
Code fragments show the sequence; `bundledNetworkData` and `service` are supplied by the host. Do not generate a new phrase on every launch. If `unlock()` returns a certificate, reuse that device. Existing credentials are add-only. The host must implement explicit device deletion/migration, recovery UX and error states; never reset Keychain automatically. The same 24 words derive the same identity as Wallet v1. A fresh app receives a different device key and role, not a different root ID. Recovery via the shared mnemonic is **transient** but exposes the phrase to the trusted host process; use trusted-device pairing instead before public release if the phrase also controls funds. Swift strings cannot guarantee zeroization. Pairing protocol and independent wallet key isolation audit are follow-up work. No seed, root signing key, vault key or financial key is persisted by this SDK. 

### Names
`IdentityWire.label` validates and normalizes `.spyder`; `light.setup` returns the authenticated `active_name` for the same identity. To claim an initial name, pass `requestedName` to setup and signSetup, explicitly confirm, submit and wait for finality. The SDK intentionally will not silently rename an existing domain. `light.resolveName` verifies a name against a certified snapshot. A name is never sufficient to authenticate. Renaming, revoking devices, controller rotation and trusted-device pairing are not implemented in the Swift SDK release.

### Scope and QA
Swift portable tests run on Linux. Apple-only CryptoKit, Keychain and Swift FFI compilation, Rust compilation and real device/network tests require macOS/Rust and have not been executed here. No production readiness or App Store approval is claimed. The full registry and BFT freshness checks use a recent local checkpoint, not proof of live tip or instant revocation. The server must independently check current device authorization on login and during sessions. See `Docs/Server-contract.md` and `Docs/QA.md`.

## Light Node synchronization (0.2.0)
Use `try await light.synchronize { progress in ... }` to advance the local checkpoint before login. The callback is not on MainActor; dispatch UI updates accordingly. `verifiedHeight` is the locally verified persisted height; `advertisedHeight` is an untrusted peer claim. `reachedAdvertisedHeight` is not proof of live tip, freshness or identity authorization. Each call handles up to 64 evidence requests, 32 MiB of evidence (at most one extra bounded download), and batches of at most 16 records / 8 MiB. Snapshot responses are separately bounded, per source. If incomplete, call again; the next call resumes from Keychain. `setup`, `verifyDevice`, `resolveName` may throw `IdentitySyncFailure.needsSynchronization(progress)`; do not attempt sign-in in that state. Source failures may fall back to another configured origin; local storage failures fail closed. Cancellation is checked before commits, not during a native Rust invocation. No background polling or automatic POST retries.

For native verification run `bash Scripts/verify-light-node.sh` on a Mac, or use the included `Verify Spyder Identity Light Node` manual GitHub Actions workflow (place it in the repository root `.github/workflows`). It tests the Rust protocol and FFI, creates the XCFramework, executes Swift-to-Rust fixture tests and builds iOS device/simulator targets. `SPYDER_REQUIRE_LIGHT_NODE=1` prevents the package silently building without its binary. These steps have not been run in this Linux environment. See `Docs/Light-Node-Stage-02.md`.
