# Spyder Personal Protocol 1.0 — cumulative integration candidate (Blocks 01–03)

**NOT PRODUCTION ACCEPTED. Test identities, test funds and synthetic secrets only.** This release consolidates all previous overlays plus additional Block 03 hardening. It does not satisfy the original complete decentralized recovery acceptance criteria. No live deployment, account migration, money movement, consensus activation or independent security audit performed.

## New changes in this candidate

- Kelvin personal-memory bundle version 2 adds validated, workspace-bound, bounded portable learning plans from active/candidate revisions and previously recovered drafts. Version 1 and legacy archives remain readable. Revoked/retired revisions are not exported as revisions; an already saved draft is independent of revision history. Drafts contain only allowlisted local operations and plan names. Evidence, execution tasks, approvals, intent bindings, external tokens and runtime state are not restored. Drafts are persisted in the encrypted ledger and exposed by `/skills` as inactive `/learn` templates. Fresh samples and explicit approval remain mandatory. No automatic execution. This is NOT full learned-state or agent restoration. The new format is not readable by older clients; update before publishing.
- Import validates draft mappings and protected-value checks before atomic SQLite commit. Restored conversation history is marked local-only and imported memory sharing permission remains false. Unknown secrets cannot be reliably detected; do not treat these checks as a comprehensive DLP system.
- Manual memory publication refuses to remove entire workspaces present in the prior remote snapshot. It still does not merge record-level concurrent edits or verify complete record history. An explicit deletion protocol is not included. The check runs before compare-and-swap publication. Existing local data is not overwritten on import.
- Storage replicas support optional operator-local `--write-allowlist FILE`. Non-loopback listeners require it. Only admitted storage locator public keys may PUT; root signatures remain mandatory. Reads are unchanged; this does not implement network registry, authentication of readers, consensus, rate limiting or storage fees. Allowlist is a test deployment admission control, not a centralized account service. It can be bypassed by a careless public reverse-proxy deployment of a loopback node: configure an allowlist for any remotely reachable instance. Restart to change the list. No change to financial consensus or Genesis.

## Verification executed in this environment

- KelvinEngine: `cd Kelvin && swift test --jobs 2` — 133 tests, zero failures, including skill draft persistence, refusal to execute imported drafts, protected-value and invalid-mapping rejection, local-only conversation restore, and refusal to drop a remote workspace.
- DesktopCore: `cd Kelvin/MacRuntime/Desktop && swift test --jobs 2` — 7 tests, zero failures. Linux protocol target only; NOT a macOS GUI build.
- Storage: `cd personal_storage && python -m unittest -v test_node` — 9 tests, zero failures; includes three-process HTTP fixture, bootstrap and admission controls. All local on a single host; no independent operators were deployed.
- Wallet: `python -m pytest -q ci/tests/test_spyder_vault_v2.py ci/tests/test_spyder_onboarding_v2.py ci/tests/test_wallet_security_foundation.py` — 8 tests, zero failures (portable tests only). New shared Apple SDK and biometric/Keychain paths were not run.
- Changed Swift source frontend parse, mirrored SDK byte equality and ZIP integrity/cumulative inclusion verified.
- Total 157 executed tests across these suites. No Xcode or Cargo available; Apple runtime tests, Swift SpyderCore native tests and Rust consensus checks are unverified. No signed builds or physical-device cross-app recovery were performed.

## Required acceptance gates — still OPEN

1. Implement consensus-anchored identity/device/manifest registry with versioned activation, historical compatibility, network discovery and freshness proofs. Verify Rust build/test, consensus safety and restart behavior before activation. No changes to existing financial consensus or Genesis in these patches. Local certificate/revocation proof is not effective network revocation.
2. Finish rootless ordinary sync with per-device delegated authority, actual revocation and key rotation; secure same-device app handoff; no repeated mnemonic entry. Existing test snapshot workflow uses manual root unlock and three configured HTTPS origins, not automatic discovery/sync.
3. Integrate shared Vault into existing applications, including safe record-level conflict resolution, deletion, full restore/import and legacy wallet financial recovery without changing addresses. Current shared test view and migration files are not a single fully integrated Vault. No financial key access for Kelvin.
4. Finish full Kelvin agents/skills/preferences portability and native macOS memory integration. Current bundle carries workspaces, records, chats, links and inactive Swift learning-plan drafts only; no OpenClaw agents, job execution state, provider authorization, Mac Studio memory or complete learning ledger.
5. Deploy independently operated replicas with funding/retention policy, abuse limits, integrity audit and recovery exercises. Test restoration on fresh iOS/macOS devices using the same 24-word phrase, with operator/device failures and malicious forks. Perform independent cryptographic review, signed CI builds and full regression tests. Do not use real funds or credentials until all gates are closed.

## Installation / packaging

Three cumulative overlays targeting the exact original repositories supplied in this conversation. Each contains all previous Block 01–03 patch paths; earlier patch ZIPs are not needed on the original baseline. These are NOT full repository replacements. Review against any changes made after the supplied originals. Installer filenames retain established conventions: `console-update*.zip`, `kelvin-update-*.zip`, exact `spider-update.zip`. The outer bundle is only for delivery; extract it, never upload it to an automatic unpacker. Existing unpackers may target main or trigger builds; use isolated test checkouts/branches, inspect the changes and run CI first. No workflow files included, no signing changes in this increment.

## Storage operator test

Create a private allowlist file with one lowercase 64-character storage locator per line (no blank lines/duplicates/comments). Use only test locators. It contains sensitive metadata, do not publish it. Example:

```
python personal_storage/node.py --directory /path/to/test-replica --bind 0.0.0.0 --port 29443 --cert /path/cert --key /path/key --write-allowlist /path/private-locators.txt
```

Use separately controlled machines and valid TLS certificates; never expose the experimental node as a production service. The prior Block 03 document describes offline replica bootstrap and high-water checkpoints, with their limitations.
