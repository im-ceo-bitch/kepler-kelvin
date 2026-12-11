# Kelvin 6.1 — cumulative Forma + native dictation

Base: kepler-kelvin-main 20.zip. Includes every file in kelvin-update-forma-6.0.zip, then merges NativeComposerKit 0.4.0 from NativeUIComponents 0.8.0 into existing Kelvin package (not a wholesale replacement). No changes to backend, signing, identity, protected password storage, or tab bar.

- Main chat: microphone instead of disabled send when empty; existing plus, editable draft, file and protected-photo callbacks remain. With text, both microphone and send appear. Real PCM waveform, tap to reveal/hide partial transcript, changing words in user accent, stop for editing, X to discard speech, arrow to send through existing validation.
- Local speech only (ru-RU/en-US based on app locale). If local recognition is unavailable, report an error; no silent server fallback. Permissions localized RU/EN. Voice data is not saved to files by this path.
- Protected input and vault retain previous behavior, no microphone. Switching context, menu, character settings, or background cancels capture; audio interruption in the active ordinary chat can preserve partial words, never sends. Existing text is preserved on cancel.
- 22 package logic tests, iOS-target Swift syntax parse, Forma profile checks and repository unpacker validation. No Apple SDK build or device verification in Linux. Test first launch permissions, mic/keyboard/audio interruptions, direct send, context switching, and actual waveform/haptics in TestFlight.

Upload only this cumulative ZIP to repository root, not alongside the earlier Forma ZIP.
