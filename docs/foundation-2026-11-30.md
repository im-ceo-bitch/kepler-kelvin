# Foundation engineering checkpoint — not a release
Base GitHub ZIP comment: `0026eb4c20f1f01bbd2c78defcb2296ad8d75b3d` (not independently verified against a live Git remote).

## Active architecture
The Xcode target compiles Kelvin/Sources/KelvinEngine and selected Kelvin/App Swift files, not Kelvin/Core, Kelvin/Features, Kelvin/Design or Kelvin/App/KelvinStore.swift. Keep these other implementations until their migration is designed; do not overwrite the current visual design. The ZIP unpacker protects workflows and rejects roots outside its allowlist. The backend is therefore located in Kelvin/Backend.

## Changes
- ModelClient: authenticated HTTPS OpenAI-compatible endpoint for a user-owned llama.cpp runtime; endpoint-specific credential reference, no redirects, current credential leak check, truncation detection. This is not on-device inference.
- RoutingPolicy: manual (default), adaptive (local first, explicitly approved providers only), privateLocal (approved local endpoint only). Workspace-scoped settings; no implicit consent to cloud fallback. A trusted private endpoint is a deployment prerequisite, not a guarantee of physical locality. HTTP 429 and selected 5xx support bounded cooldown and switching; ambiguous network errors are not automatically retried. This is chat-level routing, not durable agent task recovery.
- ContextEngine: bounded conversation history; duplicate message IDs rejected on append and import. Existing encrypted store retained, no format migration. Only the current provider credential is checked against prompt text; full secret DLP is not implemented.
- Added functional controls to the existing Connections and Vault sections. No change to visual assets or brand identity.
- Backend: admin-provisioned accounts, random 256-bit session tokens stored as hashes, expiry, revocation and account deletion. Not public registration or Sign in with Apple. No model keys, memory or conversation data in D1. Rate limiting at the edge and user-facing account integration remain required before production.

## Cloudflare deployment (not executed)
Create a D1 database named kelvin-accounts, replace the all-zero database ID in Kelvin/Backend/wrangler.toml. Configure the Worker secret PROVISION_TOKEN (32 random bytes hex-encoded), never commit it. Configure GitHub Environment kelvin-cloudflare with scoped CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID. Install docs/deploy-cloudflare.yml at .github/workflows/deploy-cloudflare.yml manually; the existing unpacker cannot write workflows. Run workflow_dispatch from main only after reviewing the configuration and tests. Review Wrangler pin and Actions pins against official releases before production. D1 migrations and deploy are separate operations, not an atomic deployment. Public website repository unchanged.

## Verification
16 Swift package tests (Linux; mock HTTP, fixture cipher), five Worker tests using real in-memory SQLite with a D1-shaped test adapter, four upstream monitor fixture tests. Swift frontend parse of active App and Engine files. No Xcode compile, Apple Keychain/biometrics tests, live model requests, actual Cloudflare D1 or live OpenClaw pairing.

## Release blockers
1. Existing TestFlight workflow requires DEVELOPMENT_TEAM, CODE_SIGN_ENTITLEMENTS, INFOPLIST_FILE and a privacy manifest in the target, but the supplied project settings do not wire them. Existing entitlements file is present but unused. No signing changes made. Reconcile with existing Team/profile before archiving.
2. OpenClaw stable client reference 2026.8.1, wire version 4; official SDK requires Node >=22.19.0 (local Node 22.16.0). Need signed challenge, actual pairing, token storage, scoped calls, reconnect and version checks against live Gateway. No approved runtime yet.
3. On-device llama.cpp XCFramework, downloadable model checksums/licenses, memory pressure benchmarks on iPhone and Mac; local provider endpoint is not a substitute.
4. CloudKit, discovery, graph, secure export format, streaming, comprehensive secret filtering, persistent provider health/cost budgets, parallel conversation execution and app-facing cloud accounts incomplete. The existing UI still serializes active requests.
5. Activate actual upstream monitoring workflow outside the unpacker; current monitor reports candidates only.

This checkpoint is not kelvin-update-002.zip and must not be uploaded to the ZIP unpacker. Preserve the source patch for further engineering.
