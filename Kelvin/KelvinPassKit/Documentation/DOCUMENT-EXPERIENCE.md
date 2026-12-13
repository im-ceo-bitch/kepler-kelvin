# Block 05 — Kelvin Document Experience

## Session contract
- Existing Vault and private document entry points use the same protected viewer. The original encrypted bytes are not modified and no new plaintext file is produced.
- The host requests the existing management authentication and authenticates the container with its document password or an existing recovery key. A successful result must belong to the current unlock attempt, workspace and host authorization epoch.
- A monotonic five-minute maximum unlocked session is enforced by the viewer with a one-second periodic check and synchronous validation before copy. Lock, close, scene deactivation, Vault revocation, workspace change and unavailable protected data discard the presentation. A stale unlock cannot publish after revocation. Cancellation does not interrupt a running native KDF; its result is discarded.
- Each revealed field is masked by default and re-masked after 30 seconds or navigation away. The renderer never executes file-provided commands. Search does not index values.
- Explicit copy uses the iOS local-only pasteboard and a 30-second OS expiration. While the viewer remains active, it clears its own unchanged item on expiration or manual lock, without erasing a subsequent copy. Backgrounding locks the viewer but intentionally allows the explicitly copied item to be pasted in another app within its remaining lifetime. Clipboard contents are readable by authorized local apps; expiration does not revoke copies already made. No guarantee against screenshots, compromised devices or forensic memory analysis is made.
- Selection is deduplicated, restricted to authenticated record IDs and reviewed in document order. All/select/clear and individual record selection work locally. Block 05 review does not write Vault records. The renderer exposes a trusted continuation callback for Block 06; it is not displayed when absent. Closing or locking clears selection.

## Release gates / Apple acceptance
1. On physical iPhone/iPad, open a synthetic file, deny Face ID, enter incorrect password, then unlock with a correct password and with an existing recovery key.
2. Cancel during a slow unlock, switch workspace, go to the background, lock the device, return from Control Center: no stale unlocked document or secret fields may be shown.
3. Verify five-minute expiry, field masking after 30 seconds, and fresh authentication after lock. Check task switcher shield, VoiceOver and Dynamic Type; no claim that iOS blocks screenshots.
4. Copy an explicitly revealed synthetic field, paste locally before expiry, verify expiration, and verify that manual lock does not erase a later unrelated clipboard item. Check behavior across device lock and Universal Clipboard; localOnly and expiration must be confirmed on-device.
5. Review selected records across sections and search, select all/clear, navigate to details and return. No records are added to Vault in this block.
6. Confirm localization and layouts, Xcode build, Apple keychain/authentication, and no regression of legacy .pass handling. Argon2id availability on Apple and independent cryptographic review remain release gates.
