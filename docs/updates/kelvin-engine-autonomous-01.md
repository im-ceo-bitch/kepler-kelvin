# Kelvin Engine — Autonomous Engine / stage 01 review candidate
23 December 2026. Cumulative additive source update after the existing Engine 0.3 review and 04A audit; repository baseline f711be427e1116cfc2bb1a9e547f0119223880cf. New Rust binary version 0.4.0, not an app-store marketing version. All work stays in kepler-kelvin, existing Kelvin and KelvinMac schemes and Cloud workspace queue. No new repository, production deployment, launchd registration, provider change or OpenClaw removal.

## Three delivery blocks

1. Autonomous Engine: independent macOS worker, one local consumer, schedule persistence, explicit review installation, receipt/restart/sleep tests.
2. Full Functional Parity: actual agent profiles and routing, permissioned skill/MCP and tool runtime, authorized provider adapters, browser/macOS execution, existing ChatPlace/Telegram/Kelvin Connect/sales/scheduling functions and consented import of memory/settings. iOS is a remote controller; native macOS operations execute on Mac. Keep installed provider CLI/OS dependencies where appropriate.
3. Production Migration: complete actual Mac acceptance, encrypted tested backup, all old/new ingress drains, transfer one executor per workload, verified rollback, then installation-specific OpenClaw removal. Never remove shared development tools by association.

## Implemented source in this update
- Scheduler module and six local CLI commands: add, list, enable, disable, tick, serve. Dedicated private scheduler SQLite DB with schema identity, WAL/FULL, durable occurrence ID before dispatch, one pending occurrence per schedule, exclusive process lock, bounded backoff for transport retry, and coalescing missed periods after sleep. Uses same Rust typed tool execution and receipt deduplication, separate local review engine queue, no arbitrary shell or provider inference. Only eight diagnostic tools are scheduled; do not use this for external mutations.
- Existing Mac app has a separate explicit non-window entrypoint `--kelvin-background-review`, which uses the same signed executable, device Keychain and existing Rust bridge, not an OpenClaw wrapper. It polls the existing device API, uses two existing slots, sends heartbeat and waits for active slots on drain. New window and background process contend for one OS lock; a read-only window does not overwrite a background heartbeat. Pair/revoke blocked if another updated process owns transport. Old app versions do not implement this lock; quit them first. This does not arbitrate other external legacy publishers.
- Build-review installs 0.4.0 as a new directory, no overwrite of 0.3.0. Workspace queue remains in 0.3.0/state to preserve exact IDs/receipts. Old binary remains for rollback. No automatic migration or wiping. No change to backend flag defaults or workflows.
- Read-only migration inventory (04A) and preparation-only launchd plist generator. Plist generation verifies Mac bundle identity and code signature and refuses direct LaunchAgents/LaunchDaemons paths; it does not bootstrap, install or run anything. File is review-only.
- iOS target and source layout unchanged. Existing Activity/Workstations remains the controller. No changes to signing, production origin, Vault or chat UI.

## Local review commands (actual Mac, after choosing a safe isolated review account / backend)
    cd Kelvin/EngineRust
    bash scripts/build-review.sh

Requires Cargo and Xcode SDK. Stop/quit all old KelvinMac versions and pause any existing local worker before testing. Existing native API origin is still api.kelvin.ac; this ZIP does not create a staging backend. Do not send existing production credentials or real jobs into an unverified review deployment. The exact background mode is explicit and should be exercised only against a verified isolated review workspace; no automatic activation. The separate local diagnostic scheduler can be tested without cloud authentication:

    mkdir -m 700 "$HOME/kelvin-scheduler-review"
    BIN="$HOME/Library/Application Support/Kelvin/Engine/0.4.0/bin/kelvin-engine"
    DB="$HOME/kelvin-scheduler-review/schedule-engine.sqlite"
    "$BIN" --db "$DB" schedule-add health system.health --interval-ms 60000
    "$BIN" --db "$DB" schedule-tick
    "$BIN" --db "$DB" schedule-list
    "$BIN" --db "$DB" list
    "$BIN" --db "$DB" schedule-serve

Stop local serve before adding/disabling schedules. On restart use the same DB and scheduler directory; deleting either can break deduplication. Do not point this at old task storage. Local schedule results remain in its private DB/outbox, not yet exposed as iOS scheduled tasks. No encryption beyond host/file protection; don't include secrets. Retention/pruning remains to be defined.

Build the KelvinMac target locally with the same signed identity, and verify the actual background entrypoint with a disposable paired review workstation. For a plist preview, select the specific signed app:

    python3 scripts/prepare-review-worker.py --app "/path/to/KelvinMac.app" --output "$HOME/kelvin-worker-review.plist"

No registration occurs. Standalone service lifecycle: explicit invocation only, existing API flags still required. To request drain, create the marker file named `drain` in the private transport-review directory under Kelvin Engine. It halts new claims; wait for all local slots and the process to finish. Compare cloud durable receipts and outstanding tasks before stopping/bootout or switching. A paused heartbeat alone is not a drain receipt. Remove the marker only for an explicit new review start. Never remove executor.lock; the OS owns its release. Signed launchd activation, graceful termination and recovery still require live acceptance before installing.

## Acceptance and status
- 60 backend Node tests passed. 18 applicable Python tests passed (5 new source/schema/plist fixtures, 4 Engine source checks, 6 migration tests, 3 workspace platform checks).
- Five Rust scheduler unit tests are supplied; Rust compiler/Cargo and Apple SDK are NOT installed in the current Linux executor. The Rust changes and Swift entrypoint are uncompiled/unverified; no native run is claimed. Xcode target remains to be compiled and signed on Mac.
- Must test actual isolated Mac review: both schemes, same Keychain authorization with background entrypoint, app window closed, service restart/crash, two claim slots and lost ACK, lock contention/UI status, manual drain with failed receipt, sleep/reconnect, old client exclusion, persistent state upgrade, local schedule and process termination. No proof of live parity yet. Live launchd install and service registration not performed.
- Next large block cannot be considered complete until above acceptance and missing function equivalents have been validated. Do not remove OpenClaw before stage 03.
