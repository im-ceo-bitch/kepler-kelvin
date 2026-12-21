# Kelvin Stability 01–05 — cumulative source update

Target: `im-ceo-bitch/kepler-kelvin`, verified against the owner-provided archive at revision `d86f4926db2f0b1e17a296742a4e89a8595b4cd2`. This is a root-relative source overlay for the existing `unpack-kelvin.yml`, not a complete repository or a patch file. The earlier four review-only checkpoints are superseded. The latest Connected Mail and Quick Runtime import changes are preserved.

## Scope

1. **App core and chat:** retryable bootstrap, reuse of local store, staged workspace and history reads, independent account/provider controls, stable chat scroll following and explicit user scroll ownership.
2. **Vault:** account/authorization/workspace/revision scoped RAM-only metadata cache; coalesced browse reads, initial/empty/refresh/error states, no repeated full-screen load on a valid warm return, scoped revocation, authorized secret reads and revision-aware updates.
3. **ChatGPT:** official existing OAuth path with issued-registration reuse, scope and account validation, separate account-link/model-list/real-response status, single-flight refresh, bounded waits, actionable errors, no invented models or automatic billable test. Actual app/client/account eligibility and callback must be verified on a physical device.
4. **Cloud and offline:** coalesced sync/retry, independent network and local commit ownership, authenticated encrypted/bounded acknowledged-base sidecar, local CAS and protected-data/authorization rechecks, no blind overwrite on missing/divergent remote state, private file mutation boundary, local recovery after cancelled post-commit refresh.
5. **Integration and recovery:** one Pass inference-to-transcript lease shared by main chat, ambient and system Quick Access; reviewed pending user message uses the same stable ID as its eventual persisted message; committed writes are never retried due to presentation refresh failure; local repair after cancellation, no synthetic fallback that can publish old transcript data after lock. File exchange receipts use the same persistence path with compensation on known pre-commit failure. History selection stages its transcript before publishing a new selected thread. Pass document panels reuse the authorized metadata flight and reject older results. Cancel owned work on authorization/session loss; initialize file sync preferences when Quick Access opened the store first.

No workflow, Xcode project signing settings, entitlements, provisioning profiles, certificates, encryption compliance or live backend configuration changes. No secret values, local user data or compiled artifacts are included. Existing local-only routing, explicit provider review, authorization and trust checks remain in use.

## Verification and owner release checklist

The final archive must pass the exact existing unpacker Python validation in a fresh checkout of the revision above. The source-only Python regression suite is run without the Swift/Xcode/runtime-dependent tests. This does not establish Apple compiler, real device, latency, OAuth, network, CloudKit or release success. No Xcode build, GitHub Actions or TestFlight run was initiated.

After the existing unpacker completes, manually run the owner's TestFlight workflow. Verify on-device with non-sensitive test records:

- Cold launch, offline launch, failed store read/retry; first and warm Vault entries, empty Vault, repeated tab changes, workspace changes, background/foreground and device lock.
- Regular chat: reviewed message immediately appears; stream, scroll away, jump to latest, stop, error/retry, long history; every completed exchange appears once after reopening, including Quick Access and ambient.
- Provider: fresh linking, cancel, denied scope, account-only link, catalog refresh, explicit inference, expiry/renewal, offline toggle, disconnect/reconnect, different account. Verify actual eligibility and browser callback; a linked identity does not by itself establish inference access.
- Vault: save/edit/reveal/delete, Face ID, document import, partial failure, preview, local-only commands; no secret values in provider payloads, no stale summaries or previews after authorization change.
- Sync: offline writes, reconnect, local edit during upload, competing device changes, failed/lost upload response, conflict, restart, wrong recovery key, CloudKit file mutation/partial restore, account change during flight. Preserve local records if reconciliation cannot safely proceed.

The final source-only result is not a guarantee of production readiness; investigate any build/device regression before release.
