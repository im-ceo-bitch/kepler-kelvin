# Kelvin Engine 04A — prerequisites for replacing OpenClaw
23 December 2026. Source update against kepler-kelvin-main at f711be427e1116cfc2bb1a9e547f0119223880cf. This is the first part of Stage 04, not a production cutover or a complete replacement.

## State at start
- Kelvin Connect reported MAC_OFFLINE; latest observed heartbeat was 2026-12-23 08:27:57 UTC.
- Task 1a927ab9-a192-4add-ad47-cd876b966eb8 failed before a fresh audit: the three configured model routes reported authentication / billing / rate-limit errors. No model-less maintenance diagnostic could be dispatched while offline.
- The cloud drain endpoint reported zero outstanding or queued jobs **for that publisher only** and admission was not paused. Other local schedulers and queues are not covered.
- Existing repository already contains Rust Engine 0.3.0 and device workspace execution. Do not duplicate the existing queue or change deployed routes.
- No OpenClaw process, account credential, job, gateway or installed file has been changed by this update.

## 1. Run read-only inventory on the actual Mac
Apply this additive ZIP using the existing update workflow or extract into a clean copy of the repository. On the Mac, from that checkout:
    
    python3 Kelvin/EngineRust/scripts/migration-preflight.py --output "$HOME/kelvin-migration-preflight.json"

The file is created exclusively with mode 0600. It is not overwritten. If the name exists, choose another name. Review before sharing; names may themselves be private. This script reads conventional OpenClaw config fields locally to enumerate identifiers (agents, plugin entries, channels, browser profiles, model providers, MCP servers). It reports launchd labels and narrowly allowlisted state, CLI presence, workspace skills and module-presence flags. It never invokes a provider, signs in, reads Keychain, memory contents, messages, browser sessions, task payloads or logs. It does not print plist arguments, arbitrary config values, raw command output or environment. It cannot prove behavior, account access, actual tool schemas, custom-path installations or TCC permission. If config is unsupported or symlinked, do local manual inspection with secrets kept local, not blind conversion.

## 2. Install isolated review engine
Only after the preflight; preserve legacy installation and queues. Read existing Stage 03 instructions. Build the **same** engine (no changed binary identity):
    
    cd Kelvin/EngineRust
    bash scripts/build-review.sh

Run on the Mac with Rust/Cargo and the Apple SDK. This tests and installs a review binary and helper in a versioned Kelvin directory; no launchd modification, no production deployment or legacy removal. If already installed, do not overwrite it. Verify the binary and existing install provenance. Check supported Codex/Claude login locally. Resolve account eligibility via official tools; no subscription extraction, API key copying or billing escalation. An actual successful non-sensitive response is required, not merely a login status.

## 3. Acceptance before moving any workload
Maintain the existing parity matrix in kelvin-engine-parity-03.json. Record non-sensitive evidence for each currently installed or actively used function and compare runtime schema, permission and result against the replacement.

| Category | Required observable acceptance |
|---|---|
| Queue, task receipts, cancellation | Existing ID and terminal result preserved, exact replay, retry policy tested, no second executor after uncertain effect |
| Provider selection | Actual authorized Codex and Claude responses; test unavailability/fallback without duplicate billable requests; Gemini if actively required |
| Agents and skills | Actual agent IDs, roles, tool schema, permission scope, routing, concurrency, custom workspace actions tested with fixtures |
| Browser and Mac | Same supported Safari/Chrome profiles without exporting sessions; AX/Screen Recording and native input tested in disposable local fixture; isolated resource locks |
| Files / developer | Scoped file operations, Git/GH, Cloudflare, Xcode/simulator workflows, builds and approved mutation checks in test repos |
| Telegram, Connect, MCP, ChatPlace | Same inbound routes, authorization and schema, receipt/dedup replay with synthetic work; no business messages sent in acceptance |
| Sales, memory, history | Restore/import consented data locally; preserve distinct sales agent identities, history and permissions; synthetic-only external actions |
| Scheduler / watchdog / service | Independent background worker and durable schedules; app closed, crash/restart, sleep/wake, offline acceptance and reconnect; no overlapping legacy and Kelvin consumers |
| Backup / restore | Locally encrypted verified backup, restored into isolated test directory, state completeness; access and secrets never uploaded |
| Production cutover | Both cloud publishers and all local ingress/jobs drained, old scheduler paused, one executor per task type, monitored canary, documented rollback test; then explicitly approve removal |

Unknown, untested and partial are NOT equivalent to ready. This inventory report always sets cutover_ready and legacy_removal_allowed to false: inventory cannot approve deletion.

## 4. Migration order once Mac is reachable
1. Refresh the local inventory and verify all actual installed agent/connector/tool schemas (not just snapshots).
2. Implement missing parity in the Kelvin repository: background worker independent of UI, scheduler, agent/skill runtime, migration adapters and missing channel/function support. Preserve the existing UI and Rust/D1 job identity.
3. Verify the signed/installed replacement on Intel Mac (and regression checks for both Apple build targets). Run non-production fixtures, restart, sleep/reconnect, authorization, receipt recovery.
4. Make a local, encrypted, tested backup before mutating legacy services. Drain **each** ingress independently; a single cloud publisher's status is insufficient. Pause old scheduling and transfer responsibility for one task type at a time. Existing jobs must not be resubmitted as new requests.
5. Confirm that all needed functions can be handled independently of OpenClaw. Test rollback while the legacy system is still recoverable. Only then stop/unregister old launchd workloads and uninstall OpenClaw with verified install-specific instructions. Securely remove residual legacy data only after verifying migration and retention requirements. Do not uninstall shared dependencies (Node, provider CLIs, Git, Xcode, etc.) just because OpenClaw uses them.

## Validation of this update
- Six new fixture tests passed on Linux (safe output, malformed/symlink config, workspace presence-only, launchd label/status output, fail-closed readiness, symlink root).
- Four existing stage-03 source-contract tests passed.
- Four backend workspace tests passed.
- Mac live inventory, actual Rust build, actual Apple SDK build, provider inference and cutover have not been performed. No claim of functional replacement.
