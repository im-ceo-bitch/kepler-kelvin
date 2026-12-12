# Kelvin Pass — Private Intelligence 2.0 / Block 05

## Cumulative update

Applies over the original `kepler-kelvin-main 3.zip`, 01–02 or 01–04. The ZIP contains only replacement/additive files, without CI, project signing changes, credentials, or database retargeting. Previously supplied Apple Silicon TestFlight YAML remains applicable. No new SQL migration beyond 0006 is needed.

## Privacy boundary

- Main Kelvin Pass chat: the review sheet exposes the exact text to send. Confirmed ordinary messages are sent to ChatGPT without automatic history, Vault titles, search queries, record IDs, attachments, document captions, memory or other chat context. The provider connection may separately send a fixed verification prompt. A deliberate ordinary message can contain user-entered information; the known-secret checks are not a universal PII detector. Do not enter secrets into the external chat.
- Vault operations are local: capture/classification, search, correction, document organization, import/preview. Local queries never call the provider. The review sheet also offers explicit local search and note storage for wording not recognized by the local router. No external fallback. Manual metadata editing is in a card's long-press context menu in Vault.
- Local search ranks normalized concepts/synonyms (RU/EN), single-character typos, exact numeric identifiers and optionally system NaturalLanguage sentence embeddings for supported languages. Embedding candidates are low-priority suggestions, not automatic selection or secret reveal. Numeric queries do not use approximate sentence matching. If the embedding is unavailable, the deterministic local matcher remains usable. This is not a full local generative model. Embedding branch requires testing on actual Apple devices.
- Legacy ordinary chat history now excludes identified protected exchanges and both sides of their linked replies. New protected exchanges persist only to the private Vault transcript. Existing provider histories and earlier cloud snapshots are not retroactively deleted by this patch; unmarked historic messages cannot be identified with certainty. Optional, separately enabled encrypted Vault sync remains supported; it is not ChatGPT. Ordinary account sync is also a separate path. Do not advertise that no bytes ever leave the device when sync or external messaging is enabled.
- Face ID stays optional and off by default. Existing installation binding, persistent sessions, manual logout/revocation and independent Spyder identity behavior are preserved.

## Apple account deletion

1. Deploy the backend before distributing the new client.
2. Configure the Cloudflare Worker `kelvin-backend` secret `APPLE_CLIENT_SECRET`: a valid Sign in with Apple ES256 client-secret JWT for `com.kelvin.ac`, generated server-side with the developer's Apple key, Team ID and Key ID. Never put a .p8 key or JWT in the repository or the app. Rotate this secret before Apple expiry. The existing deployment workflow inherits unrelated existing bindings; configure the secret directly in Cloudflare, not as a new mandatory GitHub secret.
3. When the user confirms account deletion and reauthenticates, iOS obtains the fresh Apple authorization code. The backend exchanges it at Apple's token endpoint, verifies the Apple-signed ID token and that the subject matches this authenticated Kelvin account, and revokes the returned refresh/access token. The code and provider tokens are not persisted by this implementation. No cross-account revocation.
4. If Apple is unavailable, credentials are missing, or revocation fails, Kelvin still honors confirmed deletion and tells the user to remove remaining Apple authorization manually. The original login nonce checks remain mandatory. No live Apple credentials or live revocation were available for testing.
5. Apple reference: https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple ; https://developer.apple.com/documentation/signinwithapplerestapi/revoke-tokens

## Validation performed (Linux)

- Backend Node/D1 SQLite fixture: 43/43 tests, including new exchange/revocation, wrong Apple subject, provider outage and missing secret tests.
- Portable Swift CoreChecks: installation binding, protected-pair exclusion, local synonym/typo/numeric search, route and bounded selection checks.
- Portable Swift VaultChecks: local metadata matching, slot validation, protected records and encrypted snapshot merge model.
- Portable Swift PassOfflineStoreChecks: private SQLite transcript persistence, local-only cloud exclusion and document category/size checks. Uses fixture cipher, not iOS Keychain or production encryption.
- Python unittest discovery: 10/10 tests, including 161 portable SIWC contract and 12 local HTTP transport scenarios. These are fixtures; not a real ChatGPT service test.
- Swift frontend parse, Node syntax, unpack workflow validation.

## Release gates (not yet verified)

- Build with configured Apple Silicon Xcode; compile actual Apple SDK and sign archive. Test both iPhone 11 and iPhone 13 mini.
- Test fresh install / upgrade / full delete + reinstall, Google and Apple sign-in, logout, offline profile deletion, Apple reauth deletion and revoke against a disposable test account. Confirm permanent local session is preserved on relaunch and manually revoked session is rejected.
- Activate real Spyder Identity network config and verifier; current checked-in config remains disabled. Do not substitute fake trust roots.
- Test disconnected and connected Vault: save credentials, note, file; search aliases, similar device numbers and misspellings; correct metadata from Vault; reopen, lock, and restore. Check semantic ranking on supported devices and deterministic fallback if no embedding asset exists.
- Use a controlled device/network capture with synthetic canary strings; verify no Vault title, label, query, filename, OCR content or secret appears in model request. Confirm ordinary chat sends only reviewed text; separately verify optional encrypted sync. Inspect privacy labels and review disclosures for actual enabled services. This update is not a completed external security audit or App Store approval.
