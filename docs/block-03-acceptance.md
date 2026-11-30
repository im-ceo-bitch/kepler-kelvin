# Kelvin — Independence (Block 03/03): engineering checkpoint

Status: incomplete. This is cumulative source development from `efa7fb3`, not a release, an installable update or a TestFlight build.

## Implemented in source
- iOS Infrastructure screen: select local runtime preference, create a short-lived pairing invitation with device-owner authentication, list nodes, display their recent heartbeat and expiry, submit a fixed diagnostic, refresh the queue, cancel and revoke. Automatic polling while this screen is active. The selected runtime preference does not route chat or arbitrary tasks.
- Cloudflare Worker + D1 migration: one invitation per account, 256-bit one-time code valid five minutes, hashed 30-day scoped node credential, account/node isolation, bounded queue (10 active jobs per account), 90-second claim lease, 10-minute job expiration, strict health result enum, no automatic replay of claimed work. Revocation and account deletion remove or disable runtime access. Cancellation cannot terminate an already running remote process.
- Core: Node 22 CLI for macOS/Linux enrollment and polling; scoped credential file protected by owner-only POSIX permissions. Executes only a fixed `openclaw health --json` subprocess (no shell, no raw stdout/stderr forwarded) with timeout. A successful result means the enrolled node reported exit status zero, not independent attestation. The actual OpenClaw CLI/version/Gateway was not installed or exercised in this environment. Windows secure credential storage is not implemented. No VPS rented or provisioned.
- Example launchd/systemd configuration and independent CI workflow templates for backend and Core. No host modified or service installed. iOS App Intent and suggested shortcut open the app; no wake word, automatic voice recording or Siri replacement.
- Runtime endpoints accept metadata and a fixed diagnostic result only. They do not accept passwords, prompts, memory, files, or model API keys. User-approved remote task payload exchange needs a separate privacy/security design and live tests before implementation.

## Verified in Linux
- 94 portable Swift core assertions (88 previous + 6 new).
- 29 backend Node tests (18 previous + 11 new), local SQLite adapter, generated test identity keys.
- 8 Core Node tests; mocked HTTP/subprocess.
- 1 joint integration test using the actual Worker handler, SQLite adapter and Core client with simulated OpenClaw health. No live network.
- Syntax parse of 18 app Swift files; project source references, plist/entitlements, shared scheme and workflow YAML checked. No iOS SDK type checking or Xcode build.

## Outstanding release gates (all three blocks)
| Block | Open requirements |
|---|---|
| 01 Foundation | iOS compilation and UI/device QA; actual provider and Apple authentication; live CloudKit conflict handling/automatic sync; live Cloudflare deployment, production account lifecycle and Keychain validation; signing and TestFlight. |
| 02 Intelligence | full duplex voice and interruption; adaptive model-driven Discovery; general autonomous browser actions and secure login; code repair loop; durable iOS background tasks and Live Activities; Instagram/email, richer accounting and other connectors; workspace deletion/lifecycle and security QA. |
| 03 Independence | arbitrary authorized OpenClaw task delegation (only health diagnostic present); verified agent profiles/approval policy; QR pairing and Windows; VPS provisioning; capability-based task routing, migration/recovery, scheduling and autonomous execution; Cloudflare Workflows/Queues/Durable Objects where justified; APNs; production rate limiting/retention, observability, encryption review, subscription/StoreKit setup, device/remote integration and security audit. External beta and Apple release review not started. |

## Acceptance path
1. Restore the original baseline in a clean checkout, apply cumulative patch once. Do not apply older patches first. Layout: `ios/`, `backend/`, `core/`, `workflow-templates/`, `integration-tests/`.
2. Locally run Swift portable checks, backend and Core `npm test`, and `node integration-tests/runtime-e2e.mjs`.
3. On macOS, build iOS target without signing first. Fix all compiler diagnostics and run on the target iPhones. Then provision a staging Cloudflare Worker/D1, apply migrations and configure Apple sign-in; test isolated accounts, revoked and expired access, and failed tasks against a real Mac/Linux OpenClaw node. Do not expose public production endpoints before rate limits and audit.
4. Configure signing/TestFlight secrets only after successful builds and user approval; never commit them. The workflow templates require placement in each respective repository, manual environment/configuration setup, and live validation. Do not replace the existing Kelvin MacBook service, iumrah Business or Telegram integration.
5. Close remaining functional and security gaps before distributing a release ZIP. No claim of production readiness.

References: https://docs.openclaw.ai/gateway/remote ; https://github.com/openclaw/openclaw/blob/main/docs/cli/agent.md ; https://developers.cloudflare.com/d1/reference/migrations/ .
