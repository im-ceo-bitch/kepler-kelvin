# Kelvin UI localization 04

The iOS app exposes exactly two interface languages under You → Settings → App language. Selection is stored at `kelvin.ui.language` and changes the SwiftUI locale without resetting the root view or the active workspace. Initial language follows the device if Russian, otherwise English. Voice-language settings remain separate. Localized resources are registered in the app target. UIKit system prompts use the system-selected app language; the Face ID reason follows the Kelvin preference.

The Vault composer uses the selected language through its existing configuration. Diagnostic codes, URLs, model identifiers, persisted records and actual chat content are not modified. External provider text, third-party package copy and some dynamic/interpolated strings may remain in their original language. Full Xcode archive and on-device visual verification are still required.

Catalog keys: 1104. Straightforward static labels covered: 739/739 (heuristic, not proof of complete screen coverage).
