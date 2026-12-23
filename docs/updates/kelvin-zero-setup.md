# Kelvin Zero-Setup — cumulative update

## Release boundary

This is source code and a CI build recipe, not a prebuilt macOS binary. It builds an
Intel (x86_64) Developer ID Desktop application for macOS 14 or later. The
notarized DMG is the install path for the full local operator; the existing
TestFlight/iOS client and its workflow are not replaced. The two Mac distributions
share the same app identity; do not install TestFlight over the desktop app.
The desktop app deliberately remains outside the App Store sandbox. It is a
user-session app, not a root service. Apple TCC, Keychain, Gatekeeper and account
authentication remain in charge. Installation does not grant all permissions.

## One-time GitHub preparation — no Mac Terminal

1. Upload the cumulative ZIP through the existing Kelvin ZIP unpacker and let it finish.
2. The restricted unpacker cannot write .github. Using the GitHub web editor, copy
   the exact contents of `docs/releases/kelvin-desktop-intel.yml` into a new
   `.github/workflows/kelvin-desktop-intel.yml`. Do not modify the TestFlight workflow.
3. Configure these two repository Actions secrets from the **Developer ID Application**
   certificate and its private key for team HVT4U96286, exported as password-protected
   PKCS#12:
   - `KELVIN_DEVELOPER_ID_P12_BASE64`
   - `KELVIN_DEVELOPER_ID_P12_PASSWORD`
   The existing `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_BASE64` are reused
   for notarization, provided that this team API key has the required access.
   An Apple Distribution certificate for TestFlight is not a Developer ID certificate.
   Do not send private keys, bot tokens or app passwords to ChatGPT or commit them.
4. Run **Kelvin Desktop Intel** on main. CI runs Python and Rust tests, builds the
   SwiftUI Mac target, bundles Intel Rust and Python, fixed dependencies and
   native helper, verifies the runtime, signs leaf executables and the app, builds
   the DMG, submits for notarization, staples and verifies the result. A failed
   build/signing/notarization produces no install artifact.
5. Download the successful run's Kelvin-Desktop-Intel artifact, open
   Kelvin-Desktop-Intel.dmg and drag KelvinMac.app into Applications. Open that copy.

## First run

Kelvin Zero-Setup opens automatically and can be reopened under Workstations.
The interface checks the bundled signature and engine, requests Accessibility and
Screen Recording through the native helper, and opens the relevant macOS settings.
Grant needed permissions explicitly. Full Disk Access is not automatically
grantable and is optional unless an actual task needs it. Restart if macOS requires
it; rerun the local checks. Pair using an existing valid Kelvin code. On a fresh
machine, enable the login agent through the UI; confirm Login Items if macOS prompts.
A background service runs in the logged-in user session even when the window is closed.
A sleeping or logged-out Mac is not a server. Existing OpenClaw or Kelvin services
block the fresh-start path. Service registration is not proof of fresh cloud heartbeat.

No Rust, Cargo, Python, pip, Terminal commands or Homebrew installation is required
for the bundled core itself. Existing Codex/Claude subscription CLIs, their logins,
installed browser channels, GitHub/Cloudflare authentication and Xcode tooling
remain external prerequisites for their respective functions. No third-party
credentials or externally installed CLIs are silently installed, copied or created.

## Existing OpenClaw system

On the Migration tab: inspect local service inventory; choose the two existing
publisher configs and distinct Telegram bot identities, select reviewed operator
configuration, any exact additional legacy data directory, and explicitly review
every legacy service's disposition. The app creates a new immutable plan and
private transaction, not a replacement until accepted. Tokens are entered locally
and never returned in diagnostic output. Prepare does not stop or delete services.

Record actual preflight acceptance results with local evidence. Use the UI to
pause publisher claims, drain old jobs and stop old services, create/read back an
encrypted backup, activate new services while claims are paused, confirm identities
and fresh heartbeat, then resume. The phase machine blocks uncertain receipts,
unverified backup, unknown service and changed release/config. Set a strong backup
passphrase and keep it: no password recovery mechanism is provided.

Test each capability against your actual configuration. Review local evidence after
activation and retire legacy only once all listed functions have passed. Retirement
moves exact, verified old data and service files to local quarantine and never
purges the backup. The Restore copy action restores OpenClaw to a new directory
without replacing active state; Roll back coordinates reversals without overwriting
uncertain data. Do not replace/update the signed desktop app during an in-progress
migration. Do not delete original data or old app until the acceptance is complete.
System-level or unrecognized services are deliberately blocked for individual review.

The acceptance journal records human-observed evidence; it is not an automated
claim of complete parity. Existing OpenClaw history/skills/plugins are not blindly
executed or imported. The Integrations tab uses a reviewed memory/schedule
manifest as in prior Stage 03. Schedules are disabled on import, can be reviewed
and enabled individually in the UI, and generate pending local operator actions
rather than automatically approving external effects.

## Validation

Development workspace: Linux; native macOS Xcode, Rust target build, Developer ID
signing, notarization and live TCC/launch-services integration have not run here.
The CI build and real Intel Mac first-run/cutover acceptance are required.
Python tests cover setup boundaries and earlier migration/operator logic; existing
source-contract and backend tests continue to be checked. No live service was
changed and OpenClaw was not removed by this source update.
