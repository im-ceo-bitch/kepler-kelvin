# Vault entry stability — cumulative after conversation-first

## Scope
Addresses the reported termination when selecting Vault. The exact device exception
has not yet been received. This is a risk-reduction patch, not a confirmed device
crash fix. The original encrypted records, keychain formats, credentials, cloud
configuration, app identifiers and signing settings are not migrated or reset.

- Mount Vault's protected tree on the first stable selection (80 ms cancellable
  delay); keep the tab identity afterwards. Native search owns its own tab-bar
  visibility instead of racing a manually updated tab-bar toolbar.
- Separate the native list, its dashboard/results rows and modal presentation
  chains. Publish a single authorized snapshot with unique item/field/document
  identities. Reject invalid snapshots with the existing retry UI.
- A successful unlock no longer launches a second read in parallel with the
  browse-key task; cancellation and authorization still guard commits.
- The Vault dashboard uses file icons without automatic full-document
  decryption. Automatic thumbnails in explicit photo/video categories are
  capped at 8 MiB of source bytes; explicit opens retain the 50 MiB file limit.
  Preview reads are cancellable and encrypted container sizes are bounded.
- Validate metadata sidecar sizes and record identity before decoding;
  rebuild derived metadata from the validated encrypted body when needed.

## Verification
150 Python harness tests: 133 passed, 4 skipped, 12 could not run without
swiftc and 1 could not run without clang. Four new source regressions pass.
Additional Swift fixture checks for bounded preview reads, ordinary full
opens and corrupt sidecar recovery require swiftc. No iOS build, simulator,
TestFlight or physical-device reproduction is available in the current runner.

## Release gate on native device
Before declaring the incident resolved: repeat Chat -> Vault -> ID switching
30 times, including rapid taps, active keyboard/search, app backgrounding,
Face ID enabled and disabled, offline, empty and populated workspaces.
Verify saved credentials remain intact, a 50 MiB file can be opened explicitly,
small media thumbnails remain available in their categories and corrupted
derived metadata recovers safely. Capture the exception and symbolicated
main-thread stack if termination occurs. No reinstall, deletion or key reset
should be required to verify this update.
