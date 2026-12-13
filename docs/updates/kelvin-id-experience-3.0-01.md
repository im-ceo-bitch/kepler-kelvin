# Kelvin ID Experience 3.0 — Block 01

- Rebuilt the existing profile root into Kelvin ID, with a large black account wallet, actual account identifier, and the Kelvin Passwords Wallet footer.
- Download/import capsules are explicitly disabled until Block 03 implements encrypted authenticated transfer. No plaintext export, simulated import or fake success.
- Primary routes: iCloud, Kelvin Pass, Devices. iCloud explains existing manual attachment export versus pending encrypted automatic sync. The existing server session page remains available for cloud accounts; device-only profiles have no remote sessions. The Telegram sessions redesign is reserved for Block 04.
- About, blog, privacy policy, terms, legal history, and secondary preferences are grouped. No blog entries or historical legal versions fabricated. Current bundled legal revision remains accessible. Existing account management, cloud settings, preferences, contexts, memory and connections remain reachable.
- Added 15 locale tables for new labels and availability notices.
- Reconciled the prior cumulative branding patch (including Pass 01–06 and Build Fix 02) with the actual safe-area/branding delta from 2.1. The prior 2.1 full repository archive had older source copies and included paths rejected by the updater; this ZIP contains only allowed overlay files. No backend, signing, dependency, CI or Xcode project changes.
- Preserved black splash/privacy shield and current primary app icon. Restored original interior wordmark to avoid duplicating the passwords subtitle in the existing Vault header. Edge fades are scoped to chat, not settings or drawer; bottom fade suppressed while the keyboard is active.

Validation on Linux: 21 Swift sources parsed with iOS 26 target; 22 NativeComposerKit portable tests; 16 Python static integration/localization/security tests. Apple SDK type-check, signed archive, UI/VoiceOver, Face ID, CloudKit and device runtime remain unverified.
