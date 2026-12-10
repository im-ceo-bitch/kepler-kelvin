# Kelvin Native Experience 4.0

Base: kepler-kelvin-main 17.zip. Overlay update for the existing `unpack-kelvin.yml` workflow. No new project references or dependencies; no changes to signing, versioning, server, identity, token transport, memory persistence or vault encryption.

## UI changes
- Main chat: compact ChatGPT header opens a dedicated connection/model sheet. No provider card in the conversation. Model names are presented as a list; verification still calls the existing provider. A new shared NativeComposerKit stable text dock shows plus and send/stop within the same surface. Its attachment sheet routes the existing file importer, protected screenshot and password capture callbacks. Ordinary files remain local attachment cards, not model uploads.
- Vault: four category entry points lead to the existing biometric-gated vault, with the requested category filter. The compact header opens the provider sheet. The private composer retains its protected input configuration and explicit review before remote submission. Secret capture remains separate from model submission.
- You: native grouped settings with Kelvin ID summary; account, cloud, privacy, memory, contexts and connection have dedicated pages. Language and appearance use native sheets with checkmarks. Accent uses the existing palette and AppStorage keys with a visual grid. Existing synchronization and conflict resolution actions preserved. The logout action asks for confirmation.
- Drawer: full-width touch targets, highlighted current conversation. Native tab bar retained; no extra empty footer on the chat dock. English and Russian localization maintained.
- Voice input is not added: it was disabled in the supplied app. No decorative inactive microphone button is introduced.

## Verification
- Swift frontend parse for iOS target: modified Swift source files.
- NativeComposerKit portable XCTest: 17 tests passed (existing geometry and import tests, not a runtime test of the new SwiftUI dock).
- Existing Python regression harness: 3 tests passed, including 153 portable SIWC contract scenarios, 11 HTTP fixture scenarios and 6 iCloud upload scenarios using doubles.
- No macOS/iOS SDK, Xcode, simulator, live provider or physical iPhone in the execution environment. Full SwiftUI type-check, signed build, visual and biometric verification require the existing TestFlight CI/device.

## Device acceptance checklist
1. Kelvin: open an existing chat, verify the provider card is absent; select a model through the header, verify it, send and stop a text request. Confirm keyboard, tab bar, multiline text and landscape layouts.
2. Tap plus from both chats. Confirm ordinary file import only in Kelvin and only when no staged secret fields exist. Test protected photo and password capture, cancel and save; verify no raw secret or screenshot enters an outbound request.
3. Tap each Vault category; cancel or complete device authentication. Confirm correct filter and no protected data before successful authentication. Check lock, background, context change and document preview.
4. You: change language, appearance, every accent, context and sharing preferences; verify sync and relaunch. Test conflict resolution and sign-out confirmation. Open Memory and encrypted Vault Cloud settings.
5. Check light/dark and larger text, narrow iPhone width, drawer swipe, history selection and VoiceOver.
