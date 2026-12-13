# Block 07 — Kelvin Private Intelligence Experience

## Integration
The existing Kelvin Pass chat (`KelvinVaultChat`) now offers a Kelvin Documents action chooser from its toolbar and four shortcuts in the empty conversation view. No new tab, provider, database, network API, or file format version is introduced. The existing Vault creation sheet, protected viewer, bounded file reader, and wallet transfer pages are reused.

### Example commands

| Input | Result before user confirmation |
|---|---|
| Создай защищённый документ | Open the record picker with nothing preselected |
| Создай файл со всеми рабочими аккаунтами | Suggest only password/account cards with explicit work metadata |
| Собери мои API-ключи | Suggest access-key cards |
| Сделай резервную копию | Open full wallet export |
| Открой Kelvin Document Business | Open the local encrypted-document browser filtered by Business |
| Открой Personal.kelvinpass | Open browser filtered by Personal |
| Импортируй мои пароли | Open the existing transfer/import page |
| Экспортируй все пароли | Open selection of password cards, not all record kinds |
| Create a file with code | Ordinary chat, not a private document command |

The intent parser is deterministic and offline, with richer Russian/English grammar and basic tested create/open/backup/import command phrases in all 15 app languages. It is not a general-purpose multilingual LLM. If a recognized command has an ambiguous scope, the user chooses records manually. Unknown explicit Kelvin Pass requests go to the local action chooser. Unknown ordinary prompts continue to existing cloud-review/local-chat routing. Users can always use the local shortcuts; do not type secret values into ordinary prompts.

## Security boundary
- Document-intent recognition runs before ordinary local dialogue routing and before external AI review. Both the send path and `AppState.vaultChatReply` recheck the intent.
- New document requests are ephemeral; their raw command is not appended to provider or private-chat history. The selection engine sees only UUID, native kind, title, service, project and purpose, never usernames or field values. Metadata matching is whole-token, with limited explicit synonyms; a no-match never becomes an all-record selection.
- The user must choose/confirm records and supply an archive password/recovery configuration through the existing trusted native create/transfer flow. No action is executed by an LLM response. Export/import are not silently run; the existing transfer flow enforces authentication and import preview rules.
- The document browser scopes results to the active workspace and accepts only Kelvin Pass containers after signature and envelope validation; external file open does not save or import the file. The viewer independently authenticates the encrypted contents. The bounded reader also recognizes genuine renamed containers.
- Modal requests bind to the active workspace and current Vault authorization epoch. Clear/cancel on workspace switch, background, loss of Vault authorization, expired session or protected-data unavailability. Inactive screens are privacy-shielded. Underlying task cancellation and post-await authorization checks prevent stale results from becoming visible.
- Existing manual secure field, attachment and ordinary provider-consent workflows remain intact. This change does not claim that arbitrary user-typed secret prompts can always be identified; users must still review ordinary outbound text. Encrypted iCloud behavior is unchanged.

## Native selection UI
The shared creation sheet has metadata search, selected count, choose displayed records, clear selection and per-row native kind labels. A selection can be amended before creating a file. Existing design language, dark mode and navigation are retained. No extra iOS source file registration is required; new pure Swift files live in the existing Swift Package.

## Validation limitations
The Apple UI and actual Xcode archive cannot be executed in the Linux environment. Source parse and SwiftPM Debug/Release tests do not establish Apple SDK type-checking, iPhone UI behavior or App Store readiness. Verify the action flows in TestFlight with synthetic data. Previously documented Argon2id Apple integration, independent security review and atomic crash-recovery limitations remain open. The supplied project is iPhone/iPad-targeted; no new macOS target was added in this block.
