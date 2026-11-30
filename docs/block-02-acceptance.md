# Kelvin Block 02 — continuation checkpoint / acceptance report

This is source development, not an accepted release. The three large release blocks remain unchanged. The patch is cumulative against the original `efa7fb3` source baseline (original ZIP 001 in `ios/`, plus the backend and workflow templates). Do not upload a .patch as a ZIP update.

## Changes in this continuation
- GitHub upload can start a separate read-only watcher after the confirmed commit receipt is persisted. Explicit workflow filename, exact SHA, bounded 1–30 polls, ten-second intervals; missing, skipped, unrelated, incomplete and failed runs are not success. The unpack/build template checks out the triggering SHA and fails when no ZIP exists. A process interruption between the upload receipt and follow-up submission may still require manually starting the watcher; no guaranteed 24/7 iOS execution.
- CI Diagnostics uses the GitHub jobs endpoint and a selected failed job's plain-text log endpoint. Only jobs matching the selected run ID and SHA are eligible. A short-lived signed HTTPS download redirect must match the allowlist; the second request carries no GitHub bearer token. Log size capped at 4 MB. Extracts diagnostic lines, filters common credential markers and requires human review before explicitly sending a fragment to a model. This filter is NOT a security guarantee; logs may contain confidential data. No automatic code mutation or repair commit. GitHub docs: https://docs.github.com/en/rest/actions/workflow-jobs
- Native device utilities: selected local UTF-8 CSV reconciliation with strict `id,amount` schema (same currency, no rounding tolerance), contact name lookup, reminder creation with permission and explicit approval. CSV and contacts stay on device. No XLSX, general accounting automation, calendar events, Telegram or Instagram integration.
- Voice: choice of recognition language with on-device-only availability check, optional automatic speech of completed replies, manual interruption. No full duplex, wake word, or background recording.
- Browser: actual origin display, navigation controls, isolated temporary session, optional model proposal of a URL that must be reviewed by the user. No model-generated JavaScript, form filling, credential access, or automatic website actions. Model receives only approved user instruction, never page contents.
- Local generic task result notifications, opt-in permission; limited background grace via UIKit remains. Cleanup scoped to finished jobs, preserves uncertain writes and running jobs. Full workspace deletion and lifecycle reconciliation remain open.

## Verified locally
88 portable Swift checks (30 Foundation + 58 Intelligence), 18 backend tests; syntax parse of 18 Swift app files; project file references, plist/entitlement/XML scheme/YAML parsing. These are Linux checks, not iOS type checks. No live service requests were made. See `checks/intelligence-core-local.txt`.

## Acceptance gates still open
- Foundation: actual Xcode build and TestFlight, automatic iCloud sync/conflicts, real provider and Apple identity tests, deployed Cloudflare, device Keychain/auth and release signing.
- Block 02: iOS build/typecheck/hardware tests for all tools, GitHub upload/CI/log integration test, full duplex voice and interruption, adaptive model-driven interviewing and measurable recommendations, general device actions, autonomous browser actions and secure login intervention, automatic repair loop in isolated branches with independent verification, durable background upload and Live Activities, scheduled automation, Meta/Instagram/email and richer accounting connectors, workspace lifecycle, privacy and security audit.
- Cloudflare/OpenClaw multi-device execution belongs to Block 03; do not use it to hide missing iPhone functionality.

No release ZIP should be issued as complete until acceptance criteria are met or user explicitly re-scopes them. Current environment has Swift/Linux and Node only, no Xcode, iPhone, credentials or live deployment. The new APIs need real device validation; successful portable tests cannot establish full app behavior.
