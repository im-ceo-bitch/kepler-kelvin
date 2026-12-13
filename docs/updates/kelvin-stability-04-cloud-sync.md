# Kelvin Stability & Architecture 1.0 — Block 04

## Implemented
- `snapshot/delta` GET/PUT supports ordered upserts/removals of workspaces, records, conversations, links and memory deletion markers plus preferences. Conditional reads and revision compare-and-swap protect against stale clients.
- The authoritative legacy snapshot and deletion checks are retained; clients on the previous version still use the same endpoint. New clients fall back on a 404, not on authorization or write errors.
- Migration `0009_kelvin_snapshot_delta.sql` adds a single optional encrypted transition per account (256 KiB maximum plaintext). The transition is replaced in the same D1 batch as the authoritative snapshot. Missing, obsolete, oversized or corrupt transitions fall back to a full snapshot. Large legacy snapshot writes skip journal generation to bound the extra work.
- Client uses a revision-matched baseline in memory; after relaunch, an unchanged local digest can also supply a delta base. When both sides edited independently within a live baseline, disjoint records can merge. Server validates the merged graph before it is committed locally. Overlapping changes, tombstones, competing reorder, workspace/link edits and unavailable baselines use explicit conflict resolution. No last-write-wins policy for memory records.
- Lost successful HTTP responses are recognized when the remote equals the local snapshot. CAS errors are not blindly retried; the existing periodic sync fetches a fresh revision. Vault CAS conflicts retry up to three attempts with fresh encrypted state; authorization and offline checks are repeated. Local mutations remain durable in SQLite even if sync fails.

## Privacy and limits
Ordinary cloud memory remains encrypted at rest with the server key, NOT end-to-end encrypted. Existing Vault and private CloudKit file encryption are unchanged. A separate reviewed migration, cross-device key provisioning and recovery flow are necessary before moving ordinary memory to client-only keys. Delta transport is not a new per-row server database: full snapshots remain authoritative and the existing 24 MiB memory and 512 KiB Vault limits remain. The single-transition journal does not provide arbitrary history. The live baseline consumes additional memory and is discarded on account retirement. This release does not introduce a persistent job queue, nor does it certify horizontal scalability or perform live CloudKit tests.

## Deployment
1. Apply the cumulative ZIP at the repository root (blocks 01–04). No credentials or signing configuration are included.
2. Run the existing Deploy Kelvin Backend workflow, applying migrations 0008 and 0009 as needed before deploying the Worker. Back up the production database before migrating; verify the target database and staging behavior first. No existing snapshot rows are rewritten by migration 0009.
3. Build and validate with Xcode/iOS on two devices: reconnect, concurrent edits, force quit after upload, expired sessions, old client interop, private file synchronization and Vault recovery. Do not interpret the portable checks as a production security audit.

## Tests
`node --test backend/tests/identity.test.mjs` and `python -m unittest discover -s KelvinTests -p test_cloud_delta.py -v`. The latter runs real Swift domain and SQLite code with deterministic test-only network, preferences, authentication and cipher adapters. Also run architecture and security regressions and the normal release checks. No live deployment or signed Apple build was performed.
