# Kelvin 05 — SIWC browser presentation fix

Based on cumulative localization update 04. No project or CI configuration changes.

Observed error: `OAUTH_CALLBACK · AUTH_BROWSER_UNAVAILABLE`. In the previous code this can mean a missing listener port or a missing foreground key-window presenter. The screenshot alone does not distinguish these causes.

- Restore Spyder Pass one-tap sign-in: remove Kelvin-specific confirmation dialog and local authentication before the official OpenAI sign-in. Local authentication for vault access and disconnect remains unchanged. Official consent, OAuth state/nonce/PKCE, token exchange, identity verification and Keychain remain unchanged.
- Resolve presentation from the originating card's actual window; allow visible normal-window fallback only when no originating window is available. Wait up to 8 seconds for an active, stable presenter and listener port. Confirm Safari actually attaches within 4 seconds. Suppress duplicate ready handling. Cancel pending presentation with its OAuth attempt.
- Distinguish `LOOPBACK_LISTENER` and `BROWSER_PRESENTATION` failures; never log callback URL, tokens or authorization code. Avoid cancelling sign-in solely when Safari covers the card; do not cancel a pending job on ordinary card reappearance.

## Device acceptance (not executed in Linux)
1. Install TestFlight build; open Vault and tap Continue with ChatGPT once. Official OpenAI page should present in SFSafariViewController without extra Kelvin dialogs.
2. Cancel with Done, repeat, sign in and grant eligible access; Safari should dismiss after the exact loopback callback.
3. Check model catalog and send test request. If a failure occurs, copy diagnostics (never send token/code/URL). Verify sign-in from Services too.
4. Check both languages and Vault Face ID protection. Verify disconnect still requires device authentication.

Portable SIWC/HTTP checks cover protocol and transport, not UIKit presentation; actual Xcode compilation and device authorization remain unverified.
