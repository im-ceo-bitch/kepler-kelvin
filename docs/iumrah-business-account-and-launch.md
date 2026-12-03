# Kelvin × iUmrah Business — launch and account linking

This cumulative update contains Native Experience Blocks 01–03 plus the original native Kelvin launch animation and scoped Business Account linking. It can be applied to the supplied original kepler-kelvin-main archive or the matching 3-in-1 baseline. It does not replace newer unrelated changes.

## Install
1. Push only `kelvin-update-native-experience-business-link.zip` to the root of kepler-kelvin. Wait for the unpack workflow to commit.
2. Run the existing **Deploy Kelvin Backend** workflow, `mode=deploy`. It applies migration `0005_business_link.sql` and deploys `backend/src/api.mjs` to the existing Kelvin D1/Worker configuration. No domain, secrets or CI files were changed.
3. Build the personal app with the usual TestFlight workflow. Apply the separate iUmrah Business update in lattice-mobile.
4. In Kelvin, connect the existing provisioned account at exactly `https://api.kelvin.ac` through its existing account settings. In You > iUmrah Business, create a connection code using device authorization. Copy the code (local clipboard, expires within five minutes).
5. In iUmrah Business, sign in as the owner and unlock the application. Account > Kelvin Account (also accessible from Kelvin) > paste code > connect. Confirm matching account ID. Revocation is available from either client; personal account revocation invalidates dependent business sessions.

## Scope
- Original Kelvin letter asset sequence, collapse and fade are restored in the real `KelvinInterfaceHost`, not a second root. Reduced Motion bypasses movement. Splash remains until initial startup returns, then fades even if startup reported an error.
- `/v1/business/pair` creates a single-use 64-hex code with up to 5 minutes TTL, or revokes all business links for the authenticated personal account. `/v1/business/exchange` atomically consumes the code and issues a separate token; `/v1/business/session` verifies or revokes that token. Tokens are hashed at rest. A business token cannot access personal account deletion, Telegram or normal personal-session routes. Child expiry cannot exceed parent expiry.
- This is account identity linking only. It does not implement the unimplemented unified runtime or chat sync endpoints, does not transfer Vault/personal memory, and does not link third-party model accounts. Business chat continues to use its own previously authorized iUmrah Business Bridge. A provisioned Kelvin account and separately functioning Business Bridge remain prerequisites. Shared identity is NOT evidence of shared chat history or runtime authorization.
- Old experimental `Kelvin/Backend/worker.mjs` is not deployed by the current workflow; the supported backend is `backend/src/api.mjs`. Do not deploy the old worker for this update.

## Verification
- Swift engine tests on Linux: 129 passed.
- Official backend `npm test`: 17 passed, including replay, token scope, expiry, parent revocation, and deletion.
- Swift syntax parse passed for changed app and engine files. Original Kelvin letter assets match the business repository byte-for-byte.
- No Apple SDK, Xcode or live Cloudflare credentials in this environment. iOS/macOS compilation, visual acceptance, actual backend deployment and live device pairing are outstanding. Remaining acceptance items from Blocks 01–03 are unchanged.
