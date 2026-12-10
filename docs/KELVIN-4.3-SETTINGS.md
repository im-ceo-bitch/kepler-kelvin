# Kelvin 4.3 — Personal Intelligence & Settings

Base: recoverable local ZIP entries of kepler-kelvin-main 18.zip + cumulative 4.2 overlay. This overlay contains the complete 4.2 update plus the new settings changes. The source archive lacked an end-of-central-directory record; 210 file entries were recovered with their CRCs verified. No backend or Xcode target changes in 4.3.

## Settings Design 1.0
- Native grouped settings, 52pt minimum row, 16pt row insets, 30pt semantic gradient icons, 24pt section spacing, native separators and rounded inset groups. Actual native corner radius is controlled by iOS. Root search, compact profile, no oversized group headings.
- Push navigation for account, cloud, sessions, privacy, memory, contexts, connection, appearance, language, notification permissions, help and version. Secondary pages hide the tab bar; sensitive auth/destructive confirmations retain their existing native presentations.
- Appearance previews and accent palette on one page. Existing preferences keys and cloud snapshot schema unchanged.
- Memory overview uses the Personal workspace (case insensitive). It renders saved text grouped by category, date and confirmation, not invented summaries. Other contexts have their own overview; preview and creation do not switch the active context. Activate explicitly. Edit individual entries via Edit overview. History uses actual retained revisions; deleted records and their revisions are no longer shown. This is not an automatic conversation summarizer or a full immutable audit log. Existing AI-sharing permissions and known-secret checks remain in effect. No new AI requests.
- Memory read/write methods take explicit context UUID. Compare original record to current before editing/deleting; refuse stale and cross-context operations. Sync through existing encrypted local MemoryStore and cloud snapshot flow. No new data schema.
- Existing provider connection, session revocation, cloud sync conflict resolution, Face ID toggle and account deletion actions preserved.
- Limitations: existing account data contains email/provider/ID only; editing name/avatar and server-side profile sync are not implemented. Notifications page reads actual iOS permission status, does not implement reminder delivery or app-specific sounds. Help routes to actual settings pages; no support endpoint is configured. Connection details retain the tested existing provider card. Languages remain Russian/English. No fake device names, per-component sync checks, or third-party integrations. Current account's backend is not changed. Actual app marketing/build version remains managed by existing CI.

## Validation performed
- Swift frontend parse for edited Swift files (syntax only, not iOS typecheck).
- plutil lint for Xcode project and both localizations; no duplicate localization keys.
- NativeComposerKit: 17 tests, zero failures (Linux).
- 11 scoped memory scenarios using actual AppState method bodies, real SQLite store and fixture vault/cipher; not a cryptographic test.
- 6 core, 5 persistence/migration, 3 cloud restore checks.
- 153 SIWC contract, 11 local HTTP transport, 6 iCloud control flow checks using doubles.
- 4 Forma bundle tests. See separate 4.2 and 4.1 docs for inherited features.
- ZIP CRC validation and path allowlist check.

## Xcode/TestFlight acceptance still required
1. Build both existing workflows; verify no SwiftUI typecheck errors and actual localization.
2. Open You, search for Memory/Appearance in both languages, check compact rows and independent icon colors in light/dark mode and Dynamic Type.
3. Open every secondary route, swipe back; verify no duplicated navigation or persistent tab bar.
4. Add/edit/delete a test memory; test another context without switching the active chat; verify history and per-record permission; verify cloud restore on a second device. Test stale editor after remote change.
5. Change appearance/accent/language; verify sync and restart. Toggle Face ID with device authentication; verify Vault behavior.
6. Verify live connection, account sign-out and device management only with intended test accounts. Confirm composer and Forma remain working.
