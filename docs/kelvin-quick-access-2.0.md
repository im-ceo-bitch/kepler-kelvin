# Kelvin Quick Access & Ambient Experience 2.0

This cumulative source update supersedes 1.0. It adds an actual WidgetKit extension, system input and confirmation intents, local password generation/save, and a temporary Live Activity. The existing in-app Ambient/Notch/animated Forma remains intact. This is source-tested, not an Xcode-built or device-certified release.

## Installation / signing (required before TestFlight)

1. Upload `kelvin-update-quick-access-2.0.zip` to the repository root and allow **Unpack Kelvin update** to finish. It contains the 1.0 changes as well. Do not upload the CI ZIP to the root.
2. Extract `kelvin-quick-access-2.0-ci.zip` locally and commit its two replacement files under `.github/workflows/`. The ZIP updater intentionally rejects CI files.
3. In Apple Developer Certificates, Identifiers & Profiles, register an explicit iOS App ID `com.kelvin.ac.QuickWidgets` in the existing team. Create an App Store distribution provisioning profile for that ID with the same Apple Distribution certificate used by Kelvin's current CI. No shared Keychain, App Group or iCloud entitlement is needed for the widget.
4. Add a repository Actions secret named `KELVIN_WIDGET_PROVISION_PROFILE_BASE64`, containing the base64 of that new `.mobileprovision` file. On macOS use `base64 -i /path/to/profile.mobileprovision | pbcopy`. Keep the existing app profile/certificate and ASC credentials unchanged. Do not commit profiles or certificates.
5. Run the existing TestFlight workflow. It checks both identities and signs, embeds, and verifies the extension independently. The app and widget share the same build/version numbers. No backend deployment is required.

## User experience

- iOS 26+: add Kelvin Quick Access in Control Center or a Lock Screen control slot, or the home/lock screen widget. The system presents the control configuration and chooses the UI host and placement. A branded symbol, native Ask, Generate and Save, and Protected Save controls are included.
- Menu: Ask Kelvin -> system text request -> confirm send -> reply card, with Ask another question and Continue in Kelvin. Uses existing connected ChatGPT and local private history. Subsequent questions use the existing direct question path; not a streaming multi-turn context engine in the system card. Long replies can be read in the app.
- Generate and save password -> service name (no secrets) -> confirm -> locally generate cryptographically random password -> save via existing Vault -> receipt. Works with a previously initialized encrypted workspace, without a network call for password creation. Existing passwords and private notes use the authenticated in-app protected composer, not an ordinary system string parameter. No password is returned to Shortcuts or Live Activity. System free-text prompts cannot promise secure entry or reliably detect every secret; users must not enter secrets there.
- Dynamic Island on supported hardware and Live Activity elsewhere: generic working/done status with original default Forma thumbnail and amethyst color during real operations. No secret, service name, prompt, or response is included in activity data. iOS controls presentation, lifecycle and animation. The actual edge glow, animated notch and live Forma animation are available only inside Kelvin; no public API permits a third-party overlay over SpringBoard.
- System authentication is required, and Vault authentication settings are respected. If the OS cannot perform the required additional authorization or access the initialized local store in background, fail closed; open Kelvin and try again. System dialog placement, keyboard display, and return to the Home Screen are OS-controlled.

## Verification matrix (still requires real Apple build and device)

- Clean archive with both provisioning profiles; inspect embedded widget and matching bundle versions; verify App Intents metadata and custom symbol asset compiler.
- Add each control, invoke from unlocked Home, Control Center, and locked phone; cancel Face ID; verify no writes or sends on cancellation. Verify cold launch and returning from another app.
- Ask a nonsecret question, confirm and cancel send, disconnect provider, offline mode, continue in Kelvin, repeat question, expired result token. Verify actual response card host and keyboard on target iOS versions. No promise that the OS retains a particular host or presents a keyboard for every surface.
- Generate a random password offline, reject confirmation, inspect exactly one card in the selected workspace, verify it can be revealed only through normal Vault authentication. Existing passwords must use the protected composer.
- Lock during operation, switch account/workspace, sign out/delete, concurrent intents; ensure no cross-account or cross-workspace writes/results. Test with extra Vault Face ID both enabled and disabled. Inspect extension/Live Activity/Shortcuts state for leaked secrets.
- On Dynamic Island hardware verify compact/minimal/expanded presentation, VoiceOver, large text, reduced motion, success and error dismissal; on notch-only hardware verify Live Activity instead. Test all localized controls on device.

Static checks do not establish that WidgetKit, Siri/Shortcuts, or Live Activity host behavior works on a real device. If a host cannot present the input or confirmation, the action must fail closed; the protected in-app path remains available. No external server or release credential is included.
