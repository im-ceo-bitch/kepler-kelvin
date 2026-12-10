# Kelvin Major Update 02 — network verifier and recovery

Cumulative application patch against `kepler-kelvin-main 16.zip` + Major 01. It does not alter the standalone Native UI Components archive. The existing Google and Apple flows, D1 migrations and iCloud storage are preserved. `SpyderIdentityNetwork.json` is intentionally disabled: no trusted live names-network configuration was supplied. **Do not switch on the feature until the following steps succeed.**

## Install and verify
1. Upload the single `kelvin-update-spyder-major02.zip` and run Unpack Kelvin update. Previous Major 01 need not be applied separately. Do not overwrite a locally provisioned network configuration: preserve/restore it separately after reviewing its pins. The unpacker rejects `.github`, so workflow files are provided separately. Review and place `verify-spyder-identity.yml` under `.github/workflows/`; the two optional replacement TestFlight YAML files are based on the uploaded repo's main 16 workflows. They build the Light Node when the bundled configuration is enabled. Do not replace newer CI settings blindly.
2. Run Verify Kelvin Spyder Identity before TestFlight. The Linux job tests Rust and publishes the server verifier executable; the Apple job builds the XCFramework, runs the real bridge tests and compiles Kelvin without signing. Existing TestFlight workflows remain unchanged unless you manually install their replacements. The supplied Linux artifact must be rebuilt on the actual server if architecture/OS differs.
3. Deploy Kelvin Backend to publish the app-facing routes and migration 0004 if not yet applied. No new D1 database or change to Google/Apple secrets is required. The new status response includes the configured chain ID and genesis. It is a configuration check, not a live proof.

## Required live network provisioning (operator)
The supplied blockchain archive has a separate names chain `spider-names-devnet-1` (see MESSENGER_NAME_SERVICE_BLOCK03_RU.md). The current financial devnet or identity-only lab is not the names chain. **Do not change chain ID/genesis in an existing validator database, use fixture keys, or generate an independent network for Kelvin.** Wallet and Kelvin must use the same approved names network. A network operator must provide the actual public HTTPS proof origin, independently authenticated genesis, static validator public keys/set hash, a certified bootstrap checkpoint and a minimum trusted height. No usable production deployment with these pins was supplied. New network activation/migration must preserve existing identities if relevant. This patch does not alter validators, deploy infrastructure or generate validator keys.

The same public config is used by the service and bundled iOS app. It has `enabled: true`, `anchor` (chain_id, genesis_hash, validator_set_hash), `validators` (chain_id, genesis_hash, members with public_key and power), `proof_origins` (HTTPS origins, no paths), `identity_submit_origin` (one of those origins), `max_age_ms` (1..120000), `max_future_ms` (0..30000), `minimum_height`, and `bootstrap_checkpoint` (the complete operator-approved Checkpoint from the Rust protocol: anchor, height, block_hash, timestamp_ms, balance_root, identity_root). Never trust these pins from an RPC response; confirm through the chain operator. Keep all private keys/tokens out of the config. Use a recent authenticated checkpoint to avoid thousands of sequential evidence fetches.

## Deploy the verifier on the network host
The new gateway runs on loopback behind your HTTPS reverse proxy. It expects a same-host, authenticated, identity-only upstream compatible with `gateway/identity_lab_gateway.py` in the Chain repo. That supplied gateway is explicitly experimental; use an operator-provisioned equivalent on the approved names network, not the old lab by mistake. The upstream bearer is a server file; the iOS app never receives it. The public relay only exposes snapshot, numbered evidence, and three nonfinancial mutations (identity_register, device_enroll with role kelvin, name_claim). The upstream must validate signed operations, enforce sequence and verify signatures and finality.

Build on the trusted Linux host from the reviewed checkout:

```sh
cd Kelvin/SpyderIdentityKit/LightNode/ffi
cargo test --locked
cargo build --release --locked --bin kelvin-identity-verify
```

From repository root, with the state directory created mode 0700 and token files mode 0600:

```sh
python3 backend/spyder/identity_service.py \
  --config /etc/kelvin-identity/network.json \
  --checkpoint /var/lib/kelvin-identity/checkpoint.json \
  --binary "$PWD/Kelvin/SpyderIdentityKit/LightNode/ffi/target/release/kelvin-identity-verify" \
  --upstream-port 29330 --port 29400 \
  --upstream-token-file /etc/kelvin-identity/upstream.token \
  --verifier-token-file /etc/kelvin-identity/verifier.token
```

Use an independent random verifier token (e.g. 32 random bytes hex), not the upstream token. Run as a dedicated unprivileged user; protect config, binary, state and token files. Persist state across restarts; no deletion/reset on errors. The verifier writes its high-water checkpoint atomically and locks the state directory against a second service process. This does not resist privileged disk rollback; operator-controlled protected storage and an independently confirmed height floor are necessary. Reverse proxy with TLS, per-IP rate limits, connection/size limits, no caching or credential logging; permit only the four route types shown in the source. Public write admission is intentionally limited, and upstream admission is also required. Use a supervised service and monitor availability. No permanent user private keys or files are handled here.

In Cloudflare Worker bindings (not the app, not the repository): `SPYDER_VERIFIER_URL=https://<approved-origin>/v1/identity/verify-device`, `SPYDER_VERIFIER_TOKEN` (same verifier token), `SPYDER_GENESIS_HASH` (approved genesis hash). The existing deployment workflow inherits unrelated bindings. Deploy then verify that the Worker returns the same chain and genesis as the bundle. Do not put these server credentials into the app. `verify-device` authenticates the Worker, independently checks BFT evidence and current snapshot using the existing native Rust verifier, and fails closed for stale, malformed, inactive, wrong-role, mismatching, or rollback state. Unknown/revoked devices currently return generic 503 on proof rejection, not precise 403. Bounded sync may require retries. A recently signed checkpoint is **not a proof of the latest tip**; production revocation latency and availability still require review. No session should be issued on a fake verifier response.

## Recovery UX
Existing users: link Spyder ID while authenticated with Google or Apple before switching. The Kelvin UUID is preserved; a competing link is rejected. `Recover Kelvin-created Spyder ID` accepts the 24 words locally, requires a registered identity from verified state, generates a fresh device key and uses the root to authorize a free device enrollment. Finality is checked before session issuance. Repeat the button after a queued operation or partial sync. It does not rename or register a different identity. `Resume interrupted registration` is an explicitly separate action; it can create a not-yet-registered ID and requires the original words. Existing wallet users should prefer trusted-device enrollment; do not enter a financial wallet's root phrase in Kelvin. The shared master phrase can derive financial authority elsewhere; this is a security and App Review concern. Kelvin does not persist the master phrase or implement financial derivation; memory clearing is best effort, not guaranteed zeroization. Approval/export on the Wallet side still requires integration. If you lose the phrase and have no trusted device, recovery cannot be guaranteed.

## Acceptance gates still open
- Rust executable/native iOS build and tests must pass on actual CI. Local Linux environment has no Rust toolchain or Xcode; local Swift tests only exercise portable code. Python orchestration tests use an explicit fake native verifier; Node tests use mock provider/network responses and real local SQLite/cryptography.
- Configure/deploy actual shared names network, verify real enrollment, finality, auth and recovery from a fresh iPhone. The server is an external process, not deployed by the Worker workflow. Do not claim the live feature is operational yet.
- Trusted-device approval/export UI in Wallet, continuous session revocation, device management, domain rename/management, account deletion and full security review are next-stage work. Existing legacy sign-in remains until migration is verified. Account text and encrypted vault are still stored via existing Kelvin backend; iCloud attachments are unchanged. No wallet, payment, SPD or gas features are added.
