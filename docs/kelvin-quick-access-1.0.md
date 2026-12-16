# Kelvin Quick Access 1.0 — System & Ambient Experience

Base: `12eb0a19f7fd5b2ab230eadb10cb38408f058f5a` (uploaded `kepler-kelvin-main.zip`). The update adds two Swift source files to the existing iOS 26+ application target; it does not replace the backend, identity, Vault, conversation engine, original Forma resources, release configuration, or three-tab navigation.

## Implemented code paths

- `KelvinQuickAccessIntent` returns an interactive, system-hosted Snippet. Its buttons launch Quick chat, Save password or Save private note via a foreground App Intent. The App Intents require local device authentication. Only the mode is an intent parameter; no text, credentials, account identifiers or Vault contents are handed to Shortcuts or exposed as intent results. The in-process routing request is account-bound, one-shot and expires after two minutes.
- `KelvinQuickShortcuts` exposes Quick Access and the configurable Open assistant action. In the app, use the new sparkles button beside the chat navigation menu.
- `KelvinAmbientExperience` is a native SwiftUI overlay **inside Kelvin**, with an expandable top panel beneath the safe area, the actual user-selected Forma character, spring transitions, a rotating accent-colored perimeter gradient and genuine microphone-level modulation from NativeComposerKit. Amethyst is used for the default black accent. Reduce Motion stops continuous animation; the existing character renderer handles its own reduced-motion mode.
- The existing NativeComposer supplies keyboard and on-device dictation, with no network dictation. The response can be read aloud using the existing answer-speech engine. The user reviews ordinary text before sending to the existing verified ChatGPT connection; the local intent classifier prevents explicit credential and private action requests from being routed directly to the provider. Only the currently reviewed message is sent, consistent with existing Kelvin Pass privacy semantics; old messages are not automatically supplied as model context.
- Passwords and private notes use the existing `AppState.saveVaultCard` path, with separate protected values and a secure password field. Saving is an explicit action. A success receipt appears only after the existing encrypted storage and local receipt commit succeeds. The record is available in Vault; no new plaintext store or network service was introduced. Existing optional encrypted cloud sync semantics remain unchanged.
- The fast interface always requires device-owner authentication (Face ID/Touch ID or passcode, as allowed by the system). It closes and clears drafts on backgrounding, protected-data revocation, workspace/session changes or navigation changes. It does not bypass the identity gate. Existing conversation limits apply.
- Continue in Kelvin closes the ambient UI and selects the existing Kelvin Pass chat; saved exchanges use the same selected private conversation rather than an independent history. An unsubmitted draft is not transferred.

## Activate on iPhone

1. Install the updated signed build, launch Kelvin and sign into or create a local profile.
2. Test the sparkles button in the chat toolbar first. Authenticate, save a dummy password, verify the actual Vault card, and test a reviewed ordinary chat message if ChatGPT is connected.
3. Open Shortcuts → App Shortcuts → Kelvin → Quick Access. If needed, create a custom shortcut containing the Kelvin Quick Access action. Run it and verify the system snippet and buttons.
4. In Control Center edit controls → Add a Control → Shortcut (Shortcuts) → choose the Kelvin shortcut. On the Lock Screen, customize controls and choose the Shortcut control where available. A Home Screen bookmark or Shortcuts widget can also run this shortcut. The system controls their icon and appearance. To skip the menu, use the Open assistant action and select the desired mode when configuring the shortcut.

## Explicit platform boundary / deferred work

The system snippet is a non-secret action menu, not a custom system-wide chat window. Secure typing, real AI requests, receipt presentation, the live Forma renderer and perimeter animation run in the authenticated foreground Kelvin scene. SpringBoard remains OS-owned. Public App Intents do not guarantee a custom keyboard-bearing modal at a chosen screen position, and no public API allows third-party apps to draw Siri's full-screen glow above SpringBoard. No real notch or Dynamic Island is modified; this update does not include a Live Activity/Dynamic Island extension or dedicated branded WidgetKit controls. The current release workflows enforce a single application target and single provisioning profile, so this update deliberately uses system Shortcuts controls instead of introducing an unsigned extension. Adding a dedicated WidgetKit target requires a separate App ID/profile, per-target release signing/export mapping and device testing. No private APIs, fake wallpaper or system UI impersonation are used.

## Acceptance on Xcode / real iOS

The Linux environment can parse Swift source, inspect project wiring, check resources and run source-level tests. It does not contain Xcode/iOS SDK, so it cannot type-check Apple frameworks, run App Intents metadata extraction or test a signed installation. Run the existing macOS TestFlight workflow (no new signing secret is intended for this single-target update). Check on iOS 26 and 27:

- Cold and warm activation of the App Shortcut; authenticated locked-device invocation; cancel Face ID; signed-out invocation; menu and each mode from Shortcuts and Control Center. Confirm where iOS actually renders the snippet.
- Keyboard layout in portrait, landscape and iPad, dark/light mode, Dynamic Type, Reduce Motion, VoiceOver and the existing tab bar.
- Dummy password and note: no save before pressing Save securely, no save on cancelled authentication, actual Vault record and receipt, offline behavior, error/retry and no duplicate save on rapid taps.
- Chat: no provider request before text review, explicit credential routes to protected capture, blocked document/private actions stay local, actual reply and retained conversation, unavailable connection and conversation-limit behavior, stop/read-aloud.
- Dictation permission denial, on-device support, background/interruption, real perimeter response, and cancellation. Ensure no microphone session survives dismissal.
- Lock during an entry, account/workspace switch, app backgrounding, task cancellation, and no sensitive system snippet content or app-switcher snapshot.

Reference APIs: Apple [interactive snippets](https://developer.apple.com/documentation/appintents/displaying-static-and-interactive-snippets), [App Intents](https://developer.apple.com/documentation/appintents/appintent), [Control Center shortcuts](https://support.apple.com/guide/shortcuts/apd06a9201d4/ios).
