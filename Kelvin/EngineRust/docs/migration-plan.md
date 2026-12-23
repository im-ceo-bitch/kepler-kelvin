# Kelvin Engine — migration inventory and parity gates
Source: owner-provided read-only snapshot generated 2026-12-22 14:05:32 UTC, existing audit 18 Dec and gateway handoff 20 Dec. The snapshot establishes configured/installed metadata only; it proves no live permissions, model entitlement, actual all-agent concurrency, or current provider authentication. Do not infer those from filenames. Existing OpenClaw remains untouched.

| Existing component | Replacement / ownership | Gate before production cutover |
|---|---|---|
| engine/lib tasks, store, executor, graph, router, adapters | Rust task state machine and durable store (stage 1); later graph, provider/agent runtime | Durable replay / exact receipt / resource conflict tests; reboot during actual dispatch and completion |
| governor, profiles, settings, stop, quality, engineer-guard, privacy | Rust policy, budgets, cancellation, scopes, approval pipeline | Account-specific quotas and backoff; fail closed; no unapproved effects |
| Kelvin and Kelvin Engineer; three sales agents | Rust registry with independent context, permissions and workers | Agent-specific prompt/tool behavior; preserve actual IDs; main and openclaw dirs are not additional proven active routes |
| OpenAI GPT-6.2 Sol and Codex plugin | Official supported OpenAI OAuth/Sign in with ChatGPT or Codex interface; local authorization only | Test account eligibility, no API spend by default; zero exported credentials |
| Claude CLI 2.1.334 | Official CLI using own authorized login, not extracted tokens | Confirm working subscription and allowed usage, process isolation and timeout |
| Gemini fallback | Optional authorized provider | Verify availability and quota management; disable billing escalation by default |
| Safari, Chrome, four configured browser profiles | Keep browser-specific adapters; existing CDP / Playwright routes where applicable | Actual cookies/session custody stays local; browser sessions isolated; safe native control with explicit permission |
| mac-computer-control, Peekaboo 4.9.10, Swift fixtures | Use existing Peekaboo adapter during migration; implement native macOS executor later | AX/screen permission readback, verified click/input/clipboard, global desktop lease |
| build-and-launch-ios, Git/GH and Xcode CLI | Native Mac worker and existing skills | Real staging repository, simulator build/launch, test report; App Store interactions gated |
| mac-health-report, watchdog, launchd | Separate Rust supervisor / Mac worker | Restart/crash tests; charging/sleep/offline semantics; truthful heartbeat |
| Telegram, remote-control, remote fallback, primary/secondary Connect | Compatibility adapters; preserve public task APIs and actual device auth locally | Both ingress queues, unknown claim reconciliation, exact receipts, no duplicates; no new credentials or endpoint migration without verification |
| sales-bridge, ChatPlace MCP, scheduler, inbox watcher, speech scripts | Connector and scheduler adapters | Verify scopes, actual supported operations and permissions; no commercial side effects in canary |
| skills, AGENTS/USER/MEMORY, native UI | Local permissioned workspace import and schema-based tool registry | Compare skill manifests/schema; preserve history locally, no raw memory export |
| browser profiles: imported, sales-agency, sales-freelance, sales-linkedin | Map named resources / leases | Concurrent separate profiles, serialize global desktop; no account mixing |
| local Mac x86/arm architecture unknown, cloud execution not installed | Cloud coordinator + Mac worker; server stays online once deployed | Device offline does not lose accepted tasks; reconnect resumes safe tasks only; cloud execution cannot operate sleeping Mac |
| source modules inside ~/.openclaw/workspace, engineer tools/fixtures | Read-only source audit and tests, reuse where appropriate | Exact versions / hashes / independently verified behavior; never migrate arbitrary credentials |
