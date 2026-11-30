# Foundation engineering checkpoint — 2026-11-30

Source: supplied kepler-kelvin archive, upstream SHA 0026eb4c20f1f01bbd2c78defcb2296ad8d75b3d. Cumulative patch includes previous worktree. Not a release or production approval.

## Reproducible checks
- `swift test --package-path Kelvin`: 34 tests passed on Linux, including mocked providers, graph isolation, archive migration, streaming decoder, cancellation and recovery. Apple-only code is excluded by platform guards.
- `node --test Kelvin/Backend/worker.test.mjs Kelvin/Core/upstream.test.mjs`: 13 tests passed, with local SQLite and simulated upstream responses, not Cloudflare D1 or live OpenClaw.
- `swiftc -frontend -parse Kelvin/App/*.swift Kelvin/Sources/KelvinEngine/*.swift Kelvin/NativeLlama/Sources/KelvinLlama/*.swift`: syntax only.
- `plutil -lint -- Kelvin.xcodeproj/project.pbxproj Kelvin/Info.plist Kelvin/KelvinCloud.entitlements Kelvin/PrivacyInfo.xcprivacy`: passed.
- `swift package --package-path Kelvin/NativeLlama dump-package`: manifest parsed. XCFramework download, checksum verification, C ABI linking and actual inference not performed.

## Scope and limits
- Native inference: pinned llama.cpp binary, Qwen3 ChatML only, manually imported SHA256-verified GGUF, size/thermal limits; no model catalog, actual download or physical device benchmark. Remote local endpoint requires HTTPS and explicit credentials. Adaptive routing uses approved providers only; no fallback after partial streamed output; interrupted requests can be explicitly retried. No token-based cost accounting or general tool calling yet.
- Memory: lexical retrieval, explicit graph links, adaptive local interview, JSON `.kelvin` v2 with Markdown representation and v1 import; no attachments or semantic embedding index. Manual private CloudKit snapshots, not continuous sync or end-to-end encrypted backup. No credentials in memory export; exact-match secret checks are defense in depth, not proof that all secrets are detected.
- Vault: existing Keychain and encrypted storage, biometric edits, origin-bound credentials; not a general password manager, automatic locking or complete audit system.
- OpenClaw: WSS signed read-only handshake candidate, not live paired, no chat/send or remote task execution. Candidate monitor checks official npm and GitHub release metadata, not an automatic upgrade. Existing OpenClaw installation untouched.
- Backend: account provisioning requires administrator secret, hashed bearer sessions, revocation, account deletion, audit and rate limiting. No public signup or live integration. Replace placeholder D1 database ID and reserve rate limiting namespace. Apply migrations, configure required secrets as described in deployment workflow, then deploy and verify using a test account. Never put secrets into repository files.
- Signing: restored existing Team HVT4U96286, plist and entitlements references already specified by existing CI, plus privacy resource. No certificates or profiles created or modified. Verify profile grants before archive. Bundle ID unchanged.

## Release gates
1. Apply cumulative patch on clean feature branch based on supplied archive. Do not apply previous patch separately.
2. Review and manually copy `docs/foundation-checks-workflow.yml` to `.github/workflows/` (protected by existing unpacker). Run checks without deployment; verify simulator build and pinned dependency. Workflow not executed here.
3. Test signed builds on iPhone 11 and 13 mini; benchmark local memory/thermal performance and inference cancellation. Verify CloudKit capability and real backup/restore/delete. Exercise provider streaming with authorized API keys, then simulated outages and local fallback. Complete remaining Vault, memory and router scope.
4. Verify isolated OpenClaw instance with actual pairing, read-only probe, session isolation, chat and cancellation. No changes to existing installation. Test update candidate and rollback before upgrade.
5. Activate `docs/deploy-cloudflare.yml` separately after reviewing configuration and secrets, test actual D1 and account lifecycle. Activate `docs/openclaw-monitor-workflow.yml` separately if desired. Do not deploy from the patch without review.
6. Review UI regression and run full signed TestFlight build. No final Foundation ZIP until all mandatory criteria are satisfied.
