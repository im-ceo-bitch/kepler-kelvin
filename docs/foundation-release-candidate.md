# Kelvin Foundation 0.3.0 — cumulative release candidate (002)

Base: GitHub archive `kepler-kelvin-main 2.zip`, embedded commit `0026eb4c20f1f01bbd2c78defcb2296ad8d75b3d`. This overlay incorporates both preceding Foundation patches; do not apply them separately. It does not replace unchanged design resources, `.github/workflows`, `ci`, or other repositories. Do not apply over a newer commit without reviewing overlapping changes, especially KelvinRoot.swift and the Xcode project. Bundle ID `com.kelvin.ac` and the already configured Apple team are preserved.

## Changes since the last checkpoint
- Stream output holds back possible prefixes of known secrets across chunks; the native callback has the same guard. Exact-match checking is defense in depth, not general DLP.
- Every resumed conversation request gets a new attempt ID. Stale completions and failures cannot modify the new attempt; the original user message is preserved.
- Optional Apple NaturalLanguage sentence embeddings contribute to memory ranking; unsupported languages fall back to lexical search. Bounded to 64 recent eligible records, no network and no persistent vector index. Linux tests inject a scorer; actual Apple embedding availability is unverified.
- Valid model configuration is saved by workspace when leaving Connections. No secret values are stored in UserDefaults by this feature.
- App marketing version set to 0.3.0. Build number remains controlled by existing CI.

## Verified on Linux
- `swift test --package-path Kelvin`: 38/38 tests (including mocks).
- `node --test Kelvin/Backend/worker.test.mjs Kelvin/Core/upstream.test.mjs`: 13/13 tests (local SQLite and mocked upstream).
- Swift frontend syntax parse, project/plist lint, NativeLlama package manifest parsing.
- ZIP CRC, safe path validation and dry-run with the original unpack workflow on the original archive. See accompanying SHA256 checksum.

## Required before declaring Foundation done
This is not a production release. See `docs/foundation-acceptance.md` for detailed limitations. No Xcode or devices were available. The llama.cpp binary is a pinned upstream pre-release; its download, checksum verification, linking, native inference and resource profile require a macOS/iOS build. It is not a trained Kelvin model. Signed OpenClaw WSS handshake is still a read-only probe, not full session/chat integration. Continuous CloudKit sync, semantic index, general Vault and audit/locking, budget accounting and live provider/Cloudflare checks remain incomplete. Do not call these finished.

## Safe installation and CI
1. Check the live main SHA and compare to the base above. Preserve any newer design/signing changes. The ZIP unpacker writes to main and cannot detect version conflicts; prefer verifying the overlay in a separate branch first. Do not commit unrelated updates simultaneously.
2. Copy the files in the ZIP to a clean review branch (or, after review, upload only `kelvin-update-002.zip` at repository root and let the existing `Unpack Kelvin update` run). Do not upload the old patches. Wait until the bot's unpack commit appears and the ZIP is removed.
3. Manually copy `docs/foundation-checks-workflow.yml` to `.github/workflows/foundation-checks.yml`; run it to resolve the dependency and build the iOS Simulator without signing. The unpacker intentionally refuses workflow files. If it fails, do not run the TestFlight deployment; inspect the actual error. No certificate or profile regeneration is requested.
4. `Deploy Kelvin to TestFlight` is already present; use the existing workflow only after the checks pass, with the existing credentials. Verify real iPhone 11 and 13 mini behavior.
5. Backend is in `Kelvin/Backend`. Copy `docs/deploy-cloudflare.yml` to `.github/workflows/deploy-cloudflare.yml` only when ready. Create/select D1 `kelvin-accounts`, replace the placeholder `database_id`, configure the Cloudflare environment and secrets `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, and provision the Worker secret `PROVISION_TOKEN` (random 32-byte hex, never commit it). Run the manual deploy and verify `/health` and authenticated account lifecycle in a test account. No production deploy is performed by unpacking this ZIP.
6. To enable daily OpenClaw candidate checks, copy `docs/openclaw-monitor-workflow.yml` to `.github/workflows/openclaw-monitor.yml`. Reports only; no automatic installation or approval. Do not modify the active OpenClaw installation.
