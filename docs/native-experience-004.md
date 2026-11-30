# Kelvin Native Experience — update 004

Base: `kepler-kelvin-main 5.zip`, commit `46ab03774899313027b20cca9af783961c4a6c68` (update 003 applied). This is an overlay, not a complete repository. Do not apply to a different base without review.

- Five SwiftUI tabs and a sidebar with pinned, searchable, independent sessions and context actions.
- Existing local and remote task journals, voice, browser, SQLite and Keychain retained. Basic local dialogue is deterministic, not a bundled LLM. Basic chat history is marked local-only; branches inherit the flag. Explicit archive export/backup follows the existing workflow and is not a model request.
- Guided model setup for OpenAI, Anthropic and Gemini: official setup link, secure credential field, model discovery via fixed official HTTPS endpoints, device-authorized Keychain save. Model discovery is not proof that inference or billing is enabled. Model catalog is filtered and may not include all models (no pagination).
- Existing Vault reuses the same storage with categories and a protected add sheet. No migration or second vault. Documents, automatic browser setup, subscription OAuth, Telegram, additional providers, and live remote browser viewing are not implemented by this overlay.
- No changes to Xcode project, CI, entitlements, signing, backend or database migrations. Interface strings are mostly English; real device UI and accessibility need verification.

Validation: 66 Swift Package tests passed on Linux, including four added tests; Swift syntax parsed. This does not typecheck SwiftUI against Apple's SDK or verify Keychain/biometrics, device UI, live provider access, or Xcode/TestFlight. Existing local secrets remain managed by update 003 Keychain.
