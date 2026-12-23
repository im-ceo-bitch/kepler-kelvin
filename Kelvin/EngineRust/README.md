# Kelvin Engine 1.0.0 — controlled migration candidate

Current release runbook: [final stage 03](../../docs/updates/kelvin-engine-final-03.md). Build and verify on the real Mac before switching. All previous stages are cumulative. The original design notes below are historical.

# Kelvin Engine 0.1 — Rust staging foundation

This is the FIRST isolated implementation stage. It is not a working replacement for OpenClaw yet; do not disconnect, remove, or restart the old system. No existing database, account, tasks, browser profile or connector is touched.

## Run on your Mac (where Cargo/Rust are already installed)
Unzip the archive into a new folder. Open Terminal inside kelvin-engine-01, run:

    bash scripts/verify-and-build.sh

The script tests Rust, compiles a release binary, creates a private temporary directory, demonstrates enqueue replay protection and one synthetic no-op task, then displays state and receipt. The initial build needs network access to obtain Rust dependencies from crates.io. It never uses model subscriptions and never registers launchd services. The no-op worker does not run a model or arbitrary shell/GUI commands. Keep build output and use only the separate staging database. Send the test log and any failures for the next iteration.

## Implemented code
- Rust/SQLite persistent task state, transaction isolation, WAL/FULL durability, explicit schema identity.
- Idempotency key and different-spec conflict; resource-scoped exclusion, including uncertain work.
- Atomic claims with worker lease, attempt number and random fencing token; heartbeat and expiration.
- On expired provably replay-safe task: bounded retry. On uncertain nonreplayable task: hold resource and require operator-verified reconciliation. A lease alone does not undo any external action.
- Exact idempotent terminal receipts, durable local outbox and digest-checked acknowledgment.
- Cancellation only for undispatched queued work. No false stop confirmation on running work.
- Local CLI: init, status, submit/get/list, worker-once, recover, pending-receipts, ack, cancel-queued, reconcile.
- Eight integration tests for restart, replay, stale workers, resources, receipts, cancellation, concurrent claims, and foreign database rejection.
- Migration matrix covering current Kelvin functions.

## Not done
Cloud coordinator, MCP/Telegram compatibility, actual model providers, runtime tool registry, Mac computer control, native permissions, profile/skill/data migration, scheduling supervisor, cloud device protocol and live cross-host tests. No guarantee of 24/7 service until those are built and tested. All production external side effects require adapter-specific verification and fencing; SQLite alone cannot provide exactly-once effects outside the database. Stage 1 is single-host local SQLite only, not multi-host storage. No retries of non-replayable work without operator evidence. No encryption at rest within this staging DB; never put secrets or sensitive transcripts in tasks. Private local directory and host security are required.

## Verification status at delivery
Rust compiler is not installed in the assistant's execution environment. Rust tests and build supplied but not yet executed there; on-Mac build is required. Local schema and package structure will be checked independently. Cargo.lock is to be produced by the first successful Cargo resolution and retained for subsequent reproducible builds.
