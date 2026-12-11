# Secure Vault 03 — contextual intelligence and durable chat cards

## What changed
- The main chat sends explicit, indexed **protected attachment slots** (label, index, protected flag), the user description, safe screenshot hints and up to 12 recent safe turns (2200 UTF-8 bytes) to the connected ChatGPT model. Secret values, raw screenshots, ciphertext and real card IDs are not included in model requests. The model returns title, service, project, purpose, kind, field labels and an optional clarification question. A clarification remains in the transcript; the staged secret stays in memory until the user responds or cancels/backgrounds the app. No keyword-generated card or silent fallback when inference fails.
- Connected ChatGPT decides search/correction/capture intent by meaning. The local explicit secret-save command guard remains to avoid forwarding raw password text. Search evaluates safe metadata of all cards in bounded batches, not keyword matches. Ordinary connected messages may require an extra model call for intent classification. History sharing settings still apply to normal replies; protected requests use their current conversation as explicitly requested.
- Normal chat stores the safe user description, protected attachment count and assistant response with opaque Vault UUIDs in the encrypted transcript database. The backend accepts the new bounded fields; actual credential bytes remain in Keychain/E2EE Vault only. An older conversation without these references cannot be retroactively reconstructed. An existing card still in Vault can be found and displayed again via search. A separate legacy Vault chat uses a local-only transcript, not normal cloud history.
- Cards resolve current metadata by workspace and ID every time they are displayed. The eye/copy actions require device authentication. Closing/backgrounding a chat hides any revealed values, not its card references. Missing/deleted/not-yet-restored cards show an unavailable placeholder, never cached secret values.
- Explicit corrections to recent cards are classified by ChatGPT; after device authentication, only metadata changes. IDs and secret bytes remain stable. Vault cloud metadata revisions merge in either direction; divergent simultaneous edits at the same revision are rejected rather than silently overwritten. All devices should upgrade before editing metadata.
- A failed initial transcript transaction attempts to discard the uncommitted Keychain item before cloud sync. A crash between Keychain and SQLite commits can still leave an orphan card in the Vault; the two stores do not support a common atomic transaction.

## Deployment
Unpack this overlay, deploy Kelvin backend (snapshot validation changed, no new D1 migration), then run TestFlight. The overlay is against `kepler-kelvin-main 3.zip`, including prior 01–02 features. Do not apply the old 01–02 ZIP afterward.

## Device acceptance checks (not executed here)
1. In a new chat, attach a dummy password using Password, then send `Пароль от айфона 13 минии`. Expect a protected user attachment row and a model-organized iPhone 13 mini password card with semantic purpose. Test multi-field Google OAuth with demo values; never use real credentials during acceptance testing.
2. Send a deliberately ambiguous description. If the model asks a question, answer it with the attachment still staged; confirm no card is saved before classification succeeds.
3. Ask `Найди код разблокировки моего маленького айфона`. Expect the relevant card, not a broad token-overlap result. If both iPhone 13 and 13 mini exist, check that the returned variant matches the request. Live model accuracy is not guaranteed.
4. Say `Я же сказал 13 мини` after saving an incorrectly labeled iPhone 13 card; authorize the metadata correction. Check stable card ID and unchanged dummy secret; old message cards resolve the updated title.
5. Background, switch tabs, open another chat, return, kill/reopen app. Confirm the card and user description remain in their original position. Reveal/copy with Face ID or device passcode, wait 30s, check masking. Check cloud restore with a second updated device if cloud Vault is enabled.
6. Inspect network test payloads using only dummy secrets. No secret bytes, ciphertext, original screenshot or real Vault ID should be in requests to ChatGPT. Deny Face ID, cancel model requests, disconnect network, and verify failed inference does not silently save guessed metadata.

## Local verification
Swift parser over all app/core/engine files; Linux typecheck of extracted protected AppState methods against matching stub Apple APIs; VaultChecks; CloudMemoryChecks; CoreChecks; Node backend identity suite. Full Xcode/iOS SDK typecheck, actual model calls, biometrics, and device acceptance checks require TestFlight/macOS and were not run here.

## Follow-up: verified active-dialogue receipts and semantic Vault search

The previous context planner deliberately excluded protected attachment turns and
Vault-card messages, including successful save confirmations. That caused the
model to lose the result of a local save when asked a short follow-up. The active
dialogue now projects checked, ephemeral Vault metadata and local receipts into
model context without secret values or record identifiers. The existing exclusion
of protected turns from cross-chat retrieval and memory extraction stays in place.
A locked/unavailable/deleted reference is not presented as a verified existing item.

The old Vault keyword router and ranker were removed. Ordinary messages are routed
by the connected model; explicit protected input remains a separate native action.
The Vault search evaluates all privacy-eligible summaries in bounded batches,
reduces model-selected candidates and makes one final global model decision. The
model may select up to three cards (one by default), return no match, or request
clarification. The app validates indices, caps, duplicate IDs and current records;
no keyword fallback and no generic concatenation of per-batch matches. The manual
credential search uses the same semantic selection on explicit submission. Document
filename browsing is unchanged. Account-wide memory still uses a bounded lexical
candidate shortlist followed by model selection, but that shortlist is no longer
used as a fallback if model selection fails. A scalable vector index is not included.

Tests: portable Swift core, Vault, Infinite Context, 100-card mocked-provider
pipeline, SIWC transport/contract, backend, and Swift syntax. Actual provider
semantic quality, Apple SDK compilation, Face ID and physical-device integration
require TestFlight. Large Vaults may require multiple provider calls; metadata is
sent to the connected model, never protected values. This cumulative patch is based
on `kepler-kelvin-main 19.zip` and `01-05-final-build-fix`.
