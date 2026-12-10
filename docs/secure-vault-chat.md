# Kelvin Secure Vault — chat integration, stage 1

## User flow
1. In Kelvin or Vault chat, press the composer `+`, choose Password. Add one or more fields in the native secure editor and tap Attach. A count-only protected attachment chip appears above the composer.
2. Optionally choose Protected photo in the same menu (or edit the attachment). A system photo picker feeds Apple Vision locally; the original photo and OCR text are not uploaded. Only fixed service/type hints are retained. Unmistakable supported token formats can populate secure fields; check OCR results and manually enter unsupported or masked values.
3. Send a description such as `Это Client ID и Client Secret от Google OAuth для Kelvin`. The private routing occurs before the ordinary chat pipeline. Review the automatically prefilled card. Optionally choose Classify with ChatGPT to classify the explicitly reviewed description and field labels; Save securely confirms device authentication and writes the card to the existing account/workspace Keychain vault.
4. Ask `Найди мне ключи Google-аутентификации от Kelvin` or `Найди в сейфе`. The local metadata search ranks cards. If no local result exists and ChatGPT is connected, a separate metadata-only fallback can choose numbered candidates. Device authentication is required before results are listed. Search still works offline for local matches.
5. Native card appears in the chat with independent reveal/copy actions for each field. Each action authenticates again. Revealed values hide after 30 seconds or on lifecycle changes. Copy is local-only with a requested 30-second pasteboard expiration. Vault storage uses the same cards and permits deletion via long press.

## Data boundary
- Protected draft values never enter ComposerAttachment, ComposerSubmission, regular chat history, memory or cloud sync. They remain in the native private flow until save or discard. Backgrounding or leaving the chat clears transient state.
- Stored card uses the existing account-scoped, workspace-scoped `AppleVault` Keychain (WhenUnlockedThisDeviceOnly). Old single-field records decode without migration. Metadata-only summaries contain IDs, labels, service, project, and existing legacy username. Semantic fallback deliberately excludes username.
- Cloud classification takes only user-reviewed description, fixed OCR hints, and field labels. Known staged and stored values are checked before sending; OCR text, raw photos and secret fields are never serialized into the prompt. Arbitrary secrets typed into ordinary text cannot be reliably recognized; always use the protected input. AI output is parsed as bounded structured data, not rendered as executable HTML. Search fallback is metadata-only; no model action can reveal/copy a value.
- Keychain uses existing app-level device-owner authentication, not a new Secure Enclave key hierarchy or per-record biometric ACL. `privacySensitive` is not screenshot prevention. Pasteboard expiry does not retract text already pasted elsewhere.
- Local result cards are transient chat UI, not persisted/synced messages. Saved credentials remain in the local Vault and can be found again. No automatic new-device credential recovery, Spyder Pass integration or end-to-end cloud sync in this stage. A second stage should design and audit the recovery/key hierarchy before enabling encrypted sync.

## Verification
Portable tests (from repository root):
```
swiftc Kelvin/Core/*.swift Kelvin/Sources/KelvinEngine/VaultItem.swift KelvinTests/VaultChecks.swift -o /tmp/kelvin-vault-checks
/tmp/kelvin-vault-checks
```
Also run the existing CoreChecks and perform the iOS build and device test (Face ID, cancel, background, copy, photo import, legacy entries). Linux cannot type-check SwiftUI/UIKit/Vision/Security against the Apple SDK or run an iOS simulator. The original SwiftPM engine manifest also reports missing defaultLocalization when building in this source layout; it is not the iOS Xcode target and is unchanged.
