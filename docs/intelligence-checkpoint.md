> Historical checkpoint (superseded for latest status by `block-02-acceptance.md`).

# Kelvin — Block 02 / Intelligence — engineering checkpoint

Not a release, not a ZIP to upload. Foundation is not yet accepted on an actual device. This checkpoint is cumulative against the original ZIP 001 plus the reconstructed source tree (`ios/`, `backend/`, `workflow-templates/`). It preserves previous source changes. The backend is unchanged from Foundation.

## Implemented source
- Local typed tool proposal from model (no model-controlled arbitrary execution). Provider receives the explicitly approved prompt only; no selected file, Vault secrets or memory attached. User reviews the suggested form, chooses inputs, and separately confirms execution. Supports local file metadata, GitHub ZIP create, and CI status by exact SHA. Unknown task kinds rejected.
- Activity persistent ledger, per-workspace views, states, cancellation, interrupted-write reconciliation. No automatic replay of a write. Ledger is local and separate from memory archive; workspace deletion/retention cleanup and export policy remain to be implemented. No file access outside system-selected file. Limit 10 MB; only ZIP magic check, not full archive validation. GitHub token is scoped by local workspace and repository, stored in existing Keychain; provider-side fine-grained permissions still required.
- GitHub Contents REST create-only operation: no overwrite SHA; receipt SHA is persisted with confirmed commit. Separate CI run report for a selected commit; no claim that upload equals successful build. No automatic CI retry, log download or code repair yet. GitHub API requires real integration tests.
- Voice input using Apple Speech with on-device-only recognition, Russian locale and microphone permission; transcript editable before model transfer, voice-to-task handoff, manual spoken answer via AVSpeechSynthesizer. Availability varies; no always-on activation, full-duplex streaming or automatic TTS. Voice requires iOS hardware testing.
- Discovery adaptive rule-based interview in selected workspace, saved as editable Memory records (sharing off by default); suggestions labelled according to availability. Not a full model-driven interview.
- Manual HTTPS WKWebView with nonpersistent website store; no DOM extraction or model access to credentials. Browser agent, authentication intervention and origin UI hardening remain open. No guarantee third-party sites support embedded login.
- Short iOS background execution grace using beginBackgroundTask; expiration requests cancellation, restart reconciles interrupted ledger entries. No guaranteed continuous execution or iOS 26 BGContinuedProcessingTask yet.
- Xcode project references and Info.plist usage descriptions updated; CI templates include portable tests.

## Verified in Linux
- 48 portable Swift checks (30 Foundation + 18 new); backend 18 tests from Foundation rerun successfully. All app Swift sources parsed with swiftc frontend; this is NOT iOS type checking or linking.
- Info.plist parsed and each Swift source referenced in project. No macOS SDK, simulator, iPhone, live GitHub token/API, Cloudflare deployment, or signing/TestFlight in current environment.

## Remaining acceptance work
1. Foundation: automatic iCloud sync/conflict handling, live model checks, Apple login/Cloudflare, Xcode build, Vault and device tests, signing/TestFlight.
2. Intelligence: real model/tool integration tests; full duplex and interruption; richer routine learning; native Contacts/Calendar/Shortcuts and permissions; browser allowlisted tool control and authentication; background upload/recovery and notification/Live Activities; CI workflow polling/logs/repair cycle with budget limits, no unsafe changes; Instagram and accounting connectors, task data lifecycle, security audit and regression. Do not call the block complete until these are addressed and tested or explicitly scoped out.
