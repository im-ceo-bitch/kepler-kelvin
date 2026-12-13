# Kelvin Pass Experience 2.0 — Blocks 01 + 02

Base: `kepler-kelvin-main 5.zip`, 13 December 2026. Overlay update: unzip at repository root using the existing `unpack-kelvin` workflow. No project settings, backend, database migrations, CI, signing, bundle ID or protected-value routing changes.

## Fixed scope

1. Native Composer 2.0: persistent UITextView, native keyboard, system spelling and correction suggestions, selection, IME, Unicode, multiline sizing, compact unfocused row and full-width focused editor. Plus/mic/send are below the editor while editing. Removed the separate optional attachment-title input; filename and message caption remain. The composer photo previews now fit rather than crop; full chat card redesign remains Block 03.
2. Voice Experience: reconnect the existing Speech + AVAudioEngine dictation engine to the actual KelvinVaultChat. Keep the inline waveform, cancellation, live expandable transcript, stop-to-edit and send-through-host pipeline. Add real elapsed time and smooth amplitude samples; restore previous focus on user cancellation or editable transcript completion when active. Permission request can be cancelled; context, lock, protected attachment, background and interruption invalidate capture as appropriate. No automatically sent interruption transcript. Private chat speech is always on-device; no network fallback. Recognition availability depends on OS/device/locale. This is restored speech-to-text, not a saved audio-message feature.

## Privacy boundary

The regular natural-language field now explicitly opts in to Apple's native input assistance. Dedicated secure capture and protected attachment description disable suggestions and recording; the previous private import/background cleanup remains. Keyboard settings, installed keyboards and iOS language support determine which correction UI is shown. Do not type secrets in ordinary chat: use protected capture. The existing external model review, Vault authentication, and cloud policies remain unchanged. Recognized text uses the same host submit validation and external review as typed text. No raw audio upload or stored audio files are introduced by dictation.

## Remaining roadmap (approved, not delivered here)

03 Compact Chat — document rows about 60–72 pt, compact message geometry, photos preserve aspect ratio and full-screen opening, reduce redundant cards and spacing.
04 Private Intelligence — natural-language save/search, actual local storage and category receipt, local action history and follow-up context, avoid unnecessary interstitials for local actions. Preserve explicit authorization for any external disclosure.
05 Secure Cards — local account/password result cards with authenticated reveal/copy, no secret values in external model context.
06 Production Polish — verified motion, performance, accessibility, functional and device QA.

## Validation

- Swift parser for changed iOS sources: pass (`swiftc -frontend -parse -target arm64-apple-ios17.0`). Syntax only, no Apple SDK typecheck.
- NativeComposerKit SwiftPM Linux: 22 existing platform-independent tests, 0 failures. Added UIKit-specific regression tests for native keystroke/selection synchronization, UTF-16 external draft/clear and input traits; those require iOS and were not executed here.
- iPhone verification still required: Russian/English typing and long wrapped text, emoji, selection and autocorrection popup, IME commit, rapid editing and spacebar cursor movement; compact and expanded geometry; attachment import, protected mode; microphone permission allowed/denied, waveform/timer, tap to expand transcript, stop/edit, cancel, send, repeat, language changes, tab switching, lock/background, offline recognition support; test in light/dark and on iPhone 11. Exact animation and native suggestion appearance must be verified on actual iOS.
- No claim of signed build/TestFlight or full six-block completion.
