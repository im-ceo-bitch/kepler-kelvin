# Kelvin Native Glass 08

Base: cumulative SIWC Network 07 update available in the workspace.

- NativeComposerKit from NativeUIComponents 0.5.0, with a shared 0.3.1 integration revision. Both KelvinWalletChat (actual main screen) and KelvinVaultChat use NativeComposer + NativeComposerHost. Existing SwiftUI TabView and NavigationStack are retained.
- Actual iOS 26 `glassEffect` via ComposerGlass on the composer shell; no opaque painted shell on supported systems. Accessibility Reduce Transparency and earlier systems retain fallback materials.
- The existing bridge still owns message submission, stopping, editing, model selection, dictation and reviewed text/PDF import. The model picker uses a discrete system menu; raw attachments remain disabled because the text transport does not support them. Live voice is available from home or conversation actions.
- Vault preserves explicit review, private UITextView options, request locking, background cleanup, OAuth and Keychain boundaries. No Vault contents are automatically transmitted.
- Existing transcript/rich response rendering stays intact; NativeChatKit's full transcript and flight overlay are not mounted in this update. Existing sidebar and splash are unchanged.
- Validation: Swift parse targeting arm64-apple-ios26.0, 17 platform-neutral Composer motion tests and ZIP integrity. Apple SDK type-check, TestFlight archive, device rendering and animation/FPS need real macOS/iPhone validation.

Upload one cumulative ZIP only via existing Auto Unpack.
