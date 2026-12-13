# Kelvin Stability & Architecture 1.0 — Block 02

Cumulative overlay: original repository + Block 01 + Block 02. Apply at repository root. No active UI redesign, no deletion of user data, no container format change, no change to signing identity.

## Changes
- Scene-scoped opaque non-key UIKit window on scene deactivation/background; remove on activation/disconnect. Covers presented sheets as well as navigation; does not claim to block screenshots or recording during active use. Verify App Switcher, Face ID, OAuth, iPad scene lifecycle and return to foreground on Apple hardware.
- Interactive Vault operations require an active application, current installation-bound session, available protected data, and fresh authorization epoch when appropriate. Protected data loss and session expiry clear sensitive drafts and views; stale asynchronous reloads cannot repopulate a locked dashboard. Face ID/device-passcode fallback is preserved; authentication context is invalidated after use. Existing Keychain accessibility is reinforced on writes without changing stored key bytes.
- Local sign-out completes before best-effort remote revocation (request timeout 5 seconds). Existing encrypted local storage is preserved. If remote revocation cannot be confirmed, display a localized warning; no bearer token is persisted for retry. Remote sessions may remain valid until revoked/expired. Review other active sessions after reconnecting/signing in.
- New server sessions expire after 90 days, with full provider sign-in required on expiry. Migration 0008 caps older persistent sessions at 90 days from migration, without extending shorter expiries or resurrecting expired/revoked sessions. Lazy cap covers a legacy worker issuing a persistent session during rollout. The client still relies on authoritative server 401 and keeps offline local access before a server response. Existing sessions may be affected by migration; do not deploy without reviewing this policy. Automatic short-lived access/rotating refresh token architecture is NOT implemented.
- AI inference is guarded by the active account, protected data, online setting and latest known Vault secret check. Recheck immediately before inference after provider verification/refresh and after reply. Local document operations remain local. This is defense in depth, not a general secret detector, and cannot recall requests already transmitted. Ordinary cloud conversation/memory is still server-decryptable; end-to-end encryption and snapshot migration remain Block 04. Swift String/Data copies cannot be guaranteed zeroized.
- The KelvinPass cryptographic format and recovery compatibility are unchanged. Existing AES-GCM, KDF and best-effort temporary buffer clearing were reviewed, not replaced.

## Verification performed
- Backend Node 22 SQLite fixture: 46/46 passed, including migration idempotence, expired/revoked token rejection, bounded lifetime for provider sign-ins and rollout fallback.
- Python targeted suite: 44/44 passed, including 6 new source-wiring checks and localization, UI wiring, transfer/production and local intelligence regressions. These are not Apple runtime tests.
- Swift frontend syntax parse for all App Swift files and AppleVault.swift.
- Full Python discovery and expanded target run timed out; no claim that these passed. KelvinPassKit skip-build test invocation could not find compiled test executable, so crypto suite was not rerun in this block. No Xcode or physical device available.

## Release gate
1. Apply overlay to clean repository; build TestFlight using existing workflow. Validate upgrade using disposable test accounts, not real secrets.
2. Verify Face ID and device passcode fallback, cancellation, screen locking, background while editing/previewing/sharing, app switcher and return, copy/paste expiry, OAuth, offline sign-out and warning, local file retention and restoration with same account.
3. Run the full regression suite and KelvinPassKit tests on supported environment. Review independent security audit before production.
4. Backend deployment is separate (existing manual Deploy Kelvin Backend workflow applies migration 0008). Review the 90-day policy, D1 backup and staging behavior. Migration changes existing expiries and does not revert automatically on Worker rollback. Never run migration 0006 again. Do not deploy live solely based on source tests.
5. Remaining: rotating refresh tokens, full in-flight task lifecycle cancellation/streamed output gating, stronger memory handling, external provider/privacy audit, E2EE for ordinary cloud memory (Block 04), device validation (Block 06).
