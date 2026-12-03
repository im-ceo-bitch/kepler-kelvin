# Spyder Personal Protocol — Block 02 development candidate

**Not complete, not production-ready. Use only empty test wallets and synthetic data.** This cumulative overlay builds on the exact consolidated Block 01 overlay. No live network deployment, no chain consensus/genesis changes, no automatic migration, and no Apple build verification.

## Implemented scope

- Shared Swift SDK root-only snapshot profile SPP2, mirrored byte-for-byte in both apps. Fresh AES-256 content key per snapshot, AES-GCM root wrapping, distinct HKDF domain labels for `vault` and `memory`, separate Ed25519 signing/discovery keys. Explicit 24-word recovery phrase checked against the enrolled local identity, never sent to a replica; root phrase is not persisted by this feature. No reuse of Block 01 delegated recovery keys. Keys and plaintext kept transiently in the test UI; no claim of secure memory erasure.
- Shared test Vault view in Wallet and Kelvin, same versioned payload, manual create/read/delete/publish, password/note/PDF entries. Existing local vaults remain independent. Explicit copy of eligible local entries (Wallet and Kelvin iOS), with original IDs, conflict rejection, no passkeys, no Kelvin provider tokens or financial keys. Wallet website/notes are preserved as fields. Unsupported documents and drafts are skipped; review before publishing. PDFs are stored and retrieved as bytes; full document viewing/export UI is not implemented. No AI-agent access to this test vault.
- Kelvin iOS current-workspace portable memory export and add-only restore using the existing store and secret checks. Existing workspace collisions fail rather than overwrite. Export covers workspace, records, conversations and links supported by the existing export, not all skills, agents, integrations, or preferences. Mac test Vault link only; native Mac memory adapter not implemented.
- Standalone `personal_storage/node.py` service in blockchain repo, independent of financial consensus. Signed snapshot storage with durable SQLite transaction, monotonic compare-and-swap by parent digest, idempotent same-wire retries, bounded request sizes, logical quota, TLS by default (explicit HTTP loopback only for testing). No shared database or central coordinator. No automatic node discovery; operator supplies three independent HTTPS origins. No authenticated blockchain registry yet.
- Client compares all three configured replicas before publishing. All three must acknowledge and return the new signed snapshot for success. Restore accepts at least two matching nonempty snapshots if no divergent nonempty head is observed. Interrupted one-version publication can be repaired explicitly if all nodes reachable and agree on a single parent/current pair. Competing forks and gaps are rejected, not resolved automatically. New snapshots contain entire payload, not deltas. Three independent physical operators required; three processes on one machine are a test only.

## Wire profile (SPP2)

Root canonical English 24-word mnemonic and existing identity validation from Block 01. HKDF-SHA256 IKM canonical phrase UTF-8; salt `com.spyder.wallet.root.v1`; info `storage-signing.v2.<domain>` (32 bytes, Ed25519 private seed) and `storage-wrap.v2.<domain>` (32 bytes, AES wrapping key). Domain `vault` or `memory`. Different public locators; neither the main identity public key nor item metadata is published in the wire. A node still learns locator, size, version, network access patterns.

Wire: `SPP2` ASCII [4] || storage public key [32] || sequence BE u64 [8] || previous SHA256 of full previous wire [32] || wrapped content key [60] || encrypted payload [28 + plaintext bytes] || Ed25519 signature [64]. First sequence 1 and zero parent; later sequence increases exactly one. Wrap = random nonce 12 + AES-GCM ciphertext 32 + tag 16 with header as AAD. Payload = random nonce 12 + AES-GCM ciphertext + tag 16 with header+wrap as AAD. Signature covers all preceding bytes. Maximum payload 8,000,000 bytes; maximum wire 8,000,228 bytes. Vault JSON object `{version:1,entries:[...]}` validated with unique UUID, <=500 entries, bounded strings, PDF <=3,000,000 bytes. No compression or chunking in this candidate. Memory portable format unchanged.

HTTP protocol: GET `/v1/<64 lowercase hex locator>/head` returns binary wire 200 or 404 if absent; PUT same route, application/octet-stream, exact Content-Length, returns 204 only on durable commit or idempotent retry. Invalid signature 403, fork/gap/rollback 409, quota 507. Service allows any valid root to create a locator; total quota alone does not resist Sybil/DoS. Do not expose this test server to public untrusted traffic. A public replica can return old signed snapshots: signatures alone do not guarantee latest state. A new device has no trusted finality checkpoint. Full revocation, key rotation and authoritative freshness require the unfinished consensus/device registry. Lost replica with empty state after sequence 1 cannot be automatically reseeded by this version. Data availability and deletion on external nodes cannot be guaranteed. No proof of possession, paid retention, rate limiting, peer gossip or persistent discovery. No data deletion guarantee from old backups.

## Local node testing (no deployment performed)

From blockchain checkout, in an isolated environment:

```
python -m venv .venv
. .venv/bin/activate
pip install -r personal_storage/requirements.txt
python -m unittest discover -s personal_storage -v
python personal_storage/node.py --directory /path/to/test-replica --port 29443 --insecure-loopback-test
```

For signed Apple client testing, configure three separate trusted HTTPS hostnames with certificates recognized by the device; start each replica with `--cert PATH --key PATH` and a distinct directory, restrict access at the network perimeter. Configure the three origins manually in the test screen. Use test mnemonic only. First enroll the same test identity in both applications, then Wallet > Spyder Storage > Shared Vault test; Kelvin > You > Shared Vault test or Spyder Memory Backup test. Read all replicas before editing. Publish only after review. Confirm from second app and recover with original app shut down. To repair interrupted one-version publish, use Repair. Do not point at live wallet or use real secrets.

## Verification and remaining gates

Executed here: 6 Python node tests (persistence, idempotency, tamper/wrong locator, rollback/fork/gap, domain isolation, quota atomicity, real 3-process loopback HTTP publication/repair and read with one node down); 12 existing Wallet portable regression tests; Wallet repository static verification; Swift frontend syntax parse on changed files, both SDK package manifests. Independent Python cryptographic vector added to SDK XCTest and blockchain test-vectors. XCTest and Rust Cargo tests not executed; Linux does not have Apple SDK/Xcode or Cargo in PATH. No actual Apple HTTPS session, signed device, or Mac build verified. Node test does not execute Swift client. Do not mark Block 02 complete.

Still required for acceptance: authoritative on-chain manifest/device registry and upgrade activation without invalidating old blocks; device-specific envelope and epoch rotation/revocation with no root entry in ordinary sync; fresh device discovery independent of operator list; replica bootstrap/repair beyond one version; quotas/retention and independent deployment; native single integrated Vault and migration including permissions, background/local-first sync, conflict resolution and deletion policy; portable complete Kelvin state (all workspaces, agents, skills, preferences) and macOS adapter; legacy wallet encrypted migration backup, tested recovery of financial accounts; native builds and end-to-end tests on physical devices, audited security. These are blockers, not silently deferred completed features.

## Install

Cumulative test-only overlays over the supplied original snapshots. Do not apply to a newer tree without checking diffs. Install one archive per repo, not previous iterations. Names match existing installers; Kelvin installer is main-restricted, so do local test checkout first rather than publishing to production. No workflow changes. No new credentials or private data (only explicitly public test vectors).
