# Kelvin Stability & Architecture 1.0 — Block 01

Base: `kepler-kelvin-main.zip` supplied 13 December 2026.

## Implementation

- `KelvinApp.swift` now contains only the SwiftUI app entry and locale wiring (25 lines, formerly 1,215).
- `KelvinState.swift` retains the observable compatibility facade (118 lines). Existing view calls and property names remain compatible. Business operations are organized into 11 main-actor feature extensions: PassHistory, Conversations, Security, Lifecycle, Cloud, Memory, Intelligence, Vault, Documents, Transfer and PrivateFiles. These are source-level modules, not separately compiled packages or completely independent state stores.
- `KelvinStateDependencies` is the account-scoped composition root for vault creation and local store opening. Production behavior retains the same account folder, cipher and filename. Cloud/provider injection is deferred.
- `KelvinOperationLedger` replaces manual busy booleans with typed leases and a FIFO deduplicated sync queue. Only the owner of a lease can release it; stale completion is ignored. Startup, account management, document transactions, credential mutations and cloud snapshot writes take an exclusive lease. Existing read-only paths do not take a writer lease where safe. A single exclusive writer boundary is intentional while snapshot-based sync still shares selection/storage; this does not implement fully parallel independent writers. UI busy state may now also reflect Vault sync and startup.
- Long-running biometric/document workflows take ownership before suspension or recheck after suspension. Combined local Vault search holds one lease through transcript commit instead of nesting another leased operation. Pass catalog results are discarded after cancellation, workspace change, session change or authorization epoch change.
- Scheduled sync requests are coalesced and held when another operation owns the lease. A wake timer is cleared before awaiting network I/O; new requests do not cancel an upload already underway. Pending work is retained across background/offline transitions in memory. Existing foreground/periodic sync remains in place. Durable incremental sync, network backoff and crash-persistent queues belong to Block 04.
- Centralized reporting ignores cancelled operation errors, and a retired account state cannot start new leased work. Startup validates the original session before publishing the loaded store.
- All 106 original function declarations remain present by name. Signing, bundle ID, entitlements, cryptographic formats, database migrations, backend and UI view files are unchanged. No new libraries or network services.
- Cross-file feature methods require module-internal state setters; regression checks prevent view writes to published state except the existing `status` alert channel. Separate observable feature stores and decomposition of large SwiftUI views are not completed in this update.

## Verification performed

Linux Swift 6.2.1, Swift 5 language mode for portable drivers:

- Full Python discovery suite: 78/78 passed, including five new architecture checks, existing Swift runtime fixtures, 11 scoped memory scenarios against SQLite, 12 HTTP transport scenarios, 14 local search checks and 161 SIWC contract scenarios. This run preceded the last small background/offline scheduling, error reporting and read-only result guards.
- Final targeted regression suite after those refinements: 32/32 passed (five architecture tests included).
- Final syntax parse of all `Kelvin/App/*.swift` passed; Xcode project plist lint passed.
- A source-level inventory confirmed no original function declaration names were removed. The new Xcode source references and build-phase membership are tested.

Commands:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s KelvinTests -p 'test_*.py' -v
swiftc -frontend -parse Kelvin/App/*.swift
plutil -lint -- Kelvin.xcodeproj/project.pbxproj
```

## Apple acceptance gate (not yet performed)

Use Xcode 26 and the existing non-deploying Apple preflight (`bash KelvinTests/verify_kelvin_pass_release.sh --apple-archive`). Confirm full type checking and archive. On a physical iPhone, test first launch (local and cloud), workspace switch, Pass history, streaming/cancel/retry, credential save/edit/delete, large document save and lock mid-operation, .kelvinpass export/import/recovery, sync contention and logout during sync. Test going offline/background while queued, returning active, and reconnecting. Ensure no repeated biometric prompts or unexpected loss of data. Confirm all three tabs and existing navigation behavior. Do not declare production stability until these checks are complete.

## Deployment

This update contains only changed and added files with paths relative to the repository root. Upload the `kelvin-update-01-core-architecture.zip` archive through the existing unpack workflow. No workflow or protected backend config changes. Apply to the exact base (or reconcile any changes committed after the supplied ZIP). Preserve the prior revision for rollback. No automatic signing or TestFlight upload has been performed by this work.
