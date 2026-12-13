# Kelvin Pass Experience 2.0 — Blocks 05–06

Cumulative overlay based on `kepler-kelvin-main 5.zip` and the provided 01–04 overlay. Upload exactly one `kelvin-update-*.zip` at a time. No signing, backend, provisioning, dependencies or Xcode project changes. Earlier 01–04 changes remain included. This is a source-code update, not a verified App Store binary.

## 05 — Secure Cards

- One native card implementation is shared by chat results, local search and Vault. Compact 40 pt icon/header, adaptive Amethyst accent, 44 pt touch targets, masked fixed-length field, reveal/hide action, disabled copy until the actual field has been revealed, confirmation and success haptic. No synthetic provider-specific logos or dummy credentials. Existing real metadata and multi-field items are used.
- Each reveal has an unpredictable in-memory request token and a 30-second presentation window. Only one card instance/field is allowed to display a value at a time. Changing workspace, changing active card, Vault mutation/sync, locking, session expiry, inactive/background, protected-data loss or disappearance invalidates the local reveal. Stale asynchronous results cannot re-open an invalidated presentation. Copy rechecks current field existence and active authorization. No copying via the hidden field. Secret text is never stored in the reveal policy, conversation history, or logs. Pasteboard writes are local-only with a 30-second expiration request to iOS. Copies that have already been pasted into other apps cannot be recalled.
- Existing optional device-authentication policy is preserved: once per active session when enabled, not per tap. Keychain is still used when Face ID is off. Explicit unlock state if authorization is lost while the chat remains visible. No claims of screenshot prevention, secure erasure of Swift strings, or audited cryptographic security. Native keyboard suggestions in ordinary chat remain enabled as requested; use the dedicated protected-value capture for secrets rather than typing them into ordinary text if keyboard learning is a concern.

## 06 — Production Polish

- Chat follows incoming results when reading the latest message; user scrolling upward suspends auto-follow. A 44 pt jump-to-latest control restores it. Loading older items preserves the previous first visible anchor. Live streaming, keyboard changes and thumbnail layout changes use the follow state. Reduced Motion respected for scroll and feedback transitions. These behaviors are implemented but visual/gesture QA on a physical iPhone remains outstanding.
- Transcript rows resolve documents and saved-message receipts through ID dictionaries rather than scanning the whole transcript for every row. Attachment classification and thumbnail decoding move off the main actor; bounded thumbnails retain original aspect ratio. File opening and in-flight attachment saves cancel/validate session/workspace on lifecycle changes; asynchronous document reads check authorization epoch. File save still uses the existing transactional receipt and rollback logic. Known limitations of separate stores from 03–04 remain.
- Existing app-switcher privacy cover now disables transitions; search/review sheets have an inactive privacy cover. Photos/documents keep original bytes, compact file rows remain as defined in 03–04. NativeComposerKit and original voice animation from 01–02 unchanged in this delta; the cumulative archive includes them. Default Black accent in Pass composer uses Amethyst; explicit non-Black user accent selections remain supported. Added three interface labels to all 15 locales.
- No claim of an on-device LLM or unrestricted multilingual semantic understanding. Local command/search routing is the existing RU/EN-oriented implementation. Separate optional encrypted Vault sync and explicit consent for unrelated external AI requests remain in place.

## Verification performed

- Swift parser for all Swift files in the overlay.
- NativeComposerKit portable package tests: 22 passed (17 motion/geometry, 5 dictation draft); iOS-only UIKit tests are excluded on Linux.
- PassSecureCardChecks: 16 preconditions, including stale token, wrong field, expiration, re-reveal and reset.
- PassExperienceChecks, LocalVaultSearchChecks (14), PassDocumentChecks and PassOfflineStoreChecks (SQLite with fixture cipher) compiled and executed on Linux. Verified local routing, search, receipt and restart behavior; fixture cipher is not production Keychain encryption.
- Python: 4 new static secure-card/scroll/preview wiring checks, 6 localization checks, 2 existing SIWC wiring tests passed. No network calls to live accounts performed.
- Archive validated against allowed update roots and compared byte-for-byte with files in the working tree.

## iPhone release gate (not performed here)

Use fixture credentials only. Before App Review, archive with the actual iOS SDK, install via TestFlight, and check:
1. Fast RU/EN typing, editing middle of a word, moving caret through space, native suggestion tap, IME/emoji, dictation including interruptions/denied permission, background cancel and keyboard/dock transitions.
2. ZIP + portrait screenshot + landscape image; small document bubble, unchanged proportions, no duplicate description, real saved receipt, reopen after kill, search and repeat question; verify storage error, cancellation and deleted-record behavior.
3. Search demo Google password; hidden copy disabled; tap spoiler, copy, feedback, 30-second timeout, second card hides first, long note/multiple fields, denied authentication, app-switcher/lock, switch workspace, sync/deletion. Check VoiceOver, large text and dark mode.
4. Read older messages while a result arrives; check no forced jump, older-item anchor and jump button. Scroll while thumbnails load and with keyboard/dictation visible; check original photo aspect ratios. Compare actual voice animation and typing with reference videos.
5. Verify external provider disconnected and connected paths; no private data forwarded; optional encrypted sync and explicit review flow separately. Measure scrolling and memory with many files (including a 50 MB file) on an actual iPhone.

Linux cannot typecheck SwiftUI/UIKit, run Xcode, exercise Apple Keychain/Face ID, measure UI smoothness, or certify an App Store release. Treat this archive as implementation-complete for the scoped six blocks, pending build and device acceptance, not production certification.
