# Foundation product rework — engineering checkpoint

Base: exact supplied GitHub export, commit `35716e1880efb08abbcac0b96f3b70380a4428e7`.
Status: worktree checkpoint, **not a release**, not accepted for TestFlight or production.

## Changed behavior in the active app target
- AppState remains the only active app state. New voice and browser screens are included in the existing Xcode source build phase; existing brand, Forma, icons, Bundle ID, signing settings, entitlements and workflows are untouched. The old alternate source tree is preserved for review, not compiled; its task/runtime tools are not yet migrated.
- Conversation rename, pin, archive/unarchive, deletion confirmation, active-request deletion guard, branch from selected message. Metadata persists, exports and decodes legacy records; branches use distinct identifiers. Operations are scoped to the selected workspace.
- Voice replaces the informational placeholder. Uses Apple's Speech on-device where supported, transcript review, existing model router, same conversation history, cancellation, TTS, audio interruption cleanup, recording amplitude and speaking/listening states. Turn-based; no verified full-duplex, no guaranteed Uzbek voice, no device tests.
- User-selected UTF-8 TXT/CSV/JSON import (16 KB cap) into reviewed composer draft; same workspace/conversation check. No full attachment objects, image/PDF analysis, or multimodal API payloads yet.
- Manual HTTPS-only WebKit page with temporary website data, navigation and reset, no DOM/model bridge or credential injection. Not agent browser automation.
- Separate Discover and Infrastructure routes and real saved-request status in Activity (only current workspace details). Infrastructure routes to existing connection settings; does not imply connected nodes.
- New source membership gate in `ci/verify-release.py` verifies every active App/Engine Swift source and rejects compilation of legacy parallel paths.

## Persistence
- SQLite schema version 1, per-row encryption through the existing DataCipher contract (AppleVault uses AES-GCM on Apple). Workspace, memory record, conversation metadata, individual message, graph link and request are distinct rows. Each encrypted envelope binds kind/workspace/parent/id/order to the SQL row. Only changed rows are encoded/sealed; commit is transactional, secure_delete enabled. Opaque identifiers, type, row ordering and count remain visible to local filesystem access. This is not whole-database encryption or protection against all filesystem attacks.
- Original encrypted JSON is migrated in a temporary sibling database, verified by reconstructing all records, and atomically replaced only on success. The original file remains unchanged on migration failure. Startup opens/migrates outside main actor. New DB uses the same Keychain key and file path. Older binary cannot read the new database: export existing workspaces before eventual installation, and do not downgrade without a compatible restoration procedure. No automatic deletion of old user exports/backups.
- Current actor still caches all rows in memory and computes a diff across records. Workspace-indexed on-disk layout is present; lazy loading, persistent semantic index, full data retention/deletion policy and measured performance on target devices remain required.

## Reproducible verification
- `swift test --package-path Kelvin` — 56 tests pass (38 baseline + 18 new) on Linux; includes migration, rollback, metadata tamper, encryption-call count, conversation scope/branch/pin/archive, and HTTPS URL policy. Fixture ciphers are not production encryption tests.
- `node --test Kelvin/Backend/worker.test.mjs Kelvin/Core/upstream.test.mjs` — 13 tests pass on Linux with SQLite/HTTP fixtures.
- `swiftc -frontend -parse Kelvin/App/*.swift Kelvin/Sources/KelvinEngine/*.swift` — syntax only.
- `python3 ci/verify-release.py` — static target/signing configuration check, not an Xcode build or actual signature verification.
- `plutil -lint -- Kelvin.xcodeproj/project.pbxproj Kelvin/Info.plist Kelvin/KelvinCloud.entitlements Kelvin/PrivacyInfo.xcprivacy` — static plist checks.

## Mandatory remaining gates before release
1. Consolidate remaining alternate task/device/browser and provider/approval components with AppState (do not include duplicate models). Real task runtime and browser automation are separate from manual UI.
2. OpenClaw: a separate explicitly authorized session-write candidate now submits `chat.send`, records its acknowledged run ID, and requests exact-run `chat.abort`. Requires live validation, persistent session reconciliation, policy enforcement on a dedicated isolated host, and compatibility-pinned upstream. The read-only probe remains available. Official reference: https://docs.openclaw.ai/gateway/clients and https://docs.openclaw.ai/gateway/protocol/rpc-session-control . Never automatically retry an uncertain write. Current installed Mac agent must not be touched.
3. Test native llama.cpp binary linking and local inference, managed model download/catalog and real model discovery/onboarding; test provider fallback with real authorized services.
4. Complete attachment objects and multimodal routing, message editing, voice quality and accessibility, adaptive discovery, persistent retrieval index, scalable reads, encrypted portable backups/sync, Vault audit and locking, actual backend/CloudKit connection.
5. Run Xcode build and simulator/UI tests; verify actual Apple APIs and audio behavior on iPhone 11 and 13 mini, migration of realistic existing encrypted data and device memory/thermal impact. Verify Cloudflare with provisioned D1 and credentials. None of these live gates were available in this environment.
6. Only when mandatory Foundation scope and acceptance gates pass, produce a single cumulative Foundation release. This patch preserves work; it is not an installation package.

## Remote session execution checkpoint
- `RemoteRun.swift` defines a dedicated per-task session and stable submission ID, with encrypted row persistence before transmission, exact run-ID matching, compare-and-swap updates, and uncertain status after transport failure. No automatic replay, no secret or local memory attachment. Recovery on startup does not resume uncertain external actions. Terminal assistant reply is not proof of external side effects.
- `RemoteAgentClient` adds signed WSS authentication with **only** `operator.sessions.write`; refuses broader grants and requires advertised chat.send/chat.abort. Connections requires the user's explicit attestation of a separate sandboxed Gateway, per-task confirmation and biometric management authorization. Server sandbox configuration cannot be inferred from the scope, and is not verified by the app. Never use an unrestricted existing personal agent.
- Activity lists local durable remote task records in the selected workspace. Stop is a separate RPC using the acknowledged run ID; transport ACK does not certify cancellation. A disconnect before acknowledgment cannot be cancelled safely by this client. Reconnect/history reconciliation and server-side approval handling remain mandatory before release. No automatic model routing to remote execution.
- The scoped credential is stored locally in Keychain and bound to workspace and WSS origin, with local removal; server-side revocation is separate. Task journal is intentionally excluded from portable memory archive.
- Apple socket code is syntax-checked only; no live Gateway, signing, simulator or device validation. Tests exercise state transitions and JSON protocol fixtures, not a real socket. References: https://docs.openclaw.ai/gateway/operator-scopes and https://docs.openclaw.ai/gateway/protocol/rpc-session-control .
