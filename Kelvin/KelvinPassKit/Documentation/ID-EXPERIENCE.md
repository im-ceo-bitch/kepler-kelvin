# Kelvin ID Experience — Block 08

## Navigation

Kelvin ID retains the existing Wallet card, download/import capsules, iCloud, device sessions, account/profile, appearance, preferences and legal/editorial pages. No additional tab, new app target, second Vault, new entitlement or backend service.

The existing Kelvin Pass row now opens Kelvin Pass Center. Its actions:

- Create: authorizes Vault access, obtains a workspace-scoped authorization token, opens the shared creation sheet with no records preselected. Records come only from the current workspace; the user selects them explicitly. The result is stored in the existing Vault.
- Open: same shared browser as Private Intelligence, for stored current-workspace documents or external files. Binary structure is checked before showing the independently authenticated viewer; opening does not automatically save or import.
- Download/Import wallet: existing Block 06 transfer page. New exports use `.kelvinpass`, legacy `.pass` imports remain supported. The existing export scope and conflict policy are unchanged.
- Recover document: same browser, with recovery preference carried to the viewer. Only a parsed container with a recovery slot enables and preselects recovery-key input; other documents show a password fallback. The viewer still verifies the key cryptographically. Recovery does not require a Kelvin server, but the file and its correct recovery key must exist. A restored document is not imported until the user reviews and confirms the selected records.
- Transfer history: a dedicated account-local page, bounded to 50 records, including operation type, time and internal event UUID only. New local document creation is distinguished from completed wallet export and record import. Existing `export` and `imported` history records remain decodable. Historical `export` events from older builds are not reclassified because their original operation cannot be determined. Older versions do not necessarily decode the new `created` kind after downgrading.
- About format / Kelvin Technologies: local explanatory content for `.kelvinpass` and the encrypted interface. It is not a public website release, nor an independent security audit. No claim that an encrypted file is exclusively readable by the Kelvin binary.

## Lifecycle

Center does not load secrets or call a provider. Authorization task is cancelled on background, context change, expired session, Vault lock, protected-data loss and navigation away. A request is created only after the task completes without cancellation, the original workspace is still active, and a current authorization token is available. Existing shared sheet and viewer retain independent checks and cleanup. The history page masks itself on inactive scene or expired session.

## Localization

19 new labels or explanations are translated across all 15 released interface locales. The dictionary coverage check verifies parity and placeholder consistency, not native-speaker or device layout quality.

## Acceptance gates

Build the iOS target using the existing Xcode workflow. On iPhone/iPad, exercise wallet export/import, creation with/without Face ID, cancellation, context switching, browser open, recovery with correct and incorrect keys, recovery without a slot, history update, legacy import, dark mode, RTL, VoiceOver and background lock. Test the original device/iCloud routes unchanged. Argon2 on Apple remains pending; portable exports explicitly use PBKDF2-HMAC-SHA256. Independent crypto review and real Keychain/CloudKit behavior remain release gates. The current app target declares iOS/iPadOS, not a standalone macOS target.
