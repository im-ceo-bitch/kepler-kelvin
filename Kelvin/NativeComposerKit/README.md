# NativeComposerKit 0.4.0 — Kelvin integration

Merged the original 0.4.0 dictation engine into Kelvin’s secure stable dock, retaining all host callbacks, protected attachments, private text entry, and keyboard behavior. Main chat uses local speech recognition (ru-RU or en-US); network recognition remains disabled. The microphone is intentionally disabled in protected entry, vault, inactive chat and during generation. Changing account/chat/workspace, opening navigation or character settings, or backgrounding cancels the active session without sending. A telephone/audio interruption preserves recognized text when still in the normal chat. Cancel preserves the existing typed draft; stop commits transcription to the draft; send follows existing host validation. Native glass and soft haptics are retained. See Docs/Dictation-QA.md for reference behavior and device QA. Swift package logic tests and iOS-target syntax parsing do not replace an Xcode/device build.

# Обновление 0.3.0 — motion QA candidate

Обратносуместимые добавления: `ComposerConfiguration.reportsTransitionFrames` (по умолчанию false), публичные `ComposerTransitionPart` и `ComposerTransitionFrames` для координации send-перехода с чатом. `NativeComposerHost` дополнительно учитывает docked keyboard в своем UIWindow; позиция Composer по-прежнему управляется safe area iOS. Haptic при принятом send/stop зависит от `configuration.haptics`. 17 pure Swift тестов прошли, iOS UI не проверен. Остальная документация ниже относится к исходному 0.2.0.

# NativeComposerKit 0.2.0 — device QA candidate

Independent Swift Package for iOS 17+, with no third-party dependency. iOS 26 + Xcode 26/Swift 6.2 supports public SwiftUI Liquid Glass; older SDKs/OS versions use system material. No private keyboard APIs, WebView or backend dependency. The component is not certified as 1:1.

## Build
Open `Demo/ComposerDemo.xcodeproj` in Xcode 26, select `ComposerDemo`, pick iPhone simulator or physical device, set Signing Team if required. The demo uses local data only. `Demo` contains the existing shared scheme and microphone/camera usage strings. On a Mac run `bash ../../Scripts/verify-ios.sh` from this package or use the instructions in the collection README.

## Embed
Add this directory as a local Swift Package, link `NativeComposerKit`, import the module. Use the new host for correct anchored menu hit testing and keyboard safe-area layout. Do not ignore keyboard safe area or wrap it in another keyboard-offset implementation. One host per screen.

```swift
NativeComposerHost(focused: focused) {
    MessagesView() // host content, e.g. ScrollView with .scrollDismissesKeyboard(.interactively)
} composer: {
    NativeComposer(
        text: $draft, attachments: $attachments,
        model: $selectedModel, focused: $focused,
        models: ["Instant", "Средний", "Высокий"],
        configuration: config,
        isGenerating: generating,
        onSend: { submission in persistAndSend(submission) },
        onStop: { cancelGeneration() },
        canSubmit: { submission in validate(submission) }
    )
} bottomBar: {
    YourTabBar()
}
```

`ComposerConfiguration` exposes accent/surface colors, placeholder, model prefix, several menu labels, enabled actions, native camera/audio flags, attachment limits, text/thumbnail sizes, spring response/damping, haptics, Liquid Glass and draft clearing policy. Default callbacks remain source-compatible with 0.1.0. For asynchronous persistence, set `clearOnSend=false` and clear the bindings only once the host durably accepts the payload. `canSubmit` is a synchronous validation gate. The old single `NativeComposer` usage remains available for migration; use `NativeComposerHost` for outside-tap dismissal and reliable overflow menu placement. Do not place two composers in the same host.

## Native I/O
- System `PhotosPicker`, file importer and optional `UIImagePickerController` camera. Original imported bytes preserved (camera JPEG is compressed at quality 0.9); preview downsampled with ImageIO to max 480px and stored once per attachment. Original `.image` accessor retained; UI uses `.preview`.
- Default limits: 10 items, 25 MiB/item, 75 MiB total, applied to imports. Host-prepopulated attachments are the host's responsibility. File import uses scoped, capped reads off the main actor. PhotosPicker still loads one full item into Data before checking size; file-backed PhotosPicker transfer is a remaining production optimization.
- Built-in mic disabled by default; set `builtInRecording=true`, add `NSMicrophoneUsageDescription`, and implement `onVoiceRecording(URL)`. Optional built-in camera requires `NSCameraUsageDescription`. Local AAC/M4A recording uses real metering, cancel/stop/send, 5-minute cap. Stop holds the file for explicit send; cancel removes it. The receiver owns the finished temporary URL and must move/delete it. No transcription, upload or AI voice service is included. Hosts with their own audio session should use external `onVoice` instead; recording temporarily owns the app audio session. The default recording callback deletes the file.

## Motion implementation
`ComposerMorph` interpolates five dimensions (expansion, text height, attachment height, send-button presence, recording presence), with a persistent UITextView and interpolating placeholder. `ComposerGeometry` supplies one point-space model for shell/controls. Compact 46pt, side inset 20pt; focused default 92pt, inset 8pt; configurable thumb size 120pt. These are approximate measurements from the 512px video at a nominal 375pt viewport, not original design constants. Keyboard motion comes from iOS safe area and native responders, not a simulated keyboard. `NativeComposerHost` renders the anchored + menu at the actual button anchor; localized panels have a blurred source and gradient-masked material. The model thumb follows the finger, snaps to a discrete stop and dismisses after a short settling interval. Recording leaves attachments and keyboard focus intact.

## Honest limitations
- UI code is parsed targeting iOS, **not typechecked/compiled/ran against Apple SDK in this environment**. No measured frame rate, device hit-testing, actual interrupt/reversal latency or pixel match. The numerical tests exercise geometry/math, not SwiftUI layout or animation.
- Blur combines uniform source blur and gradient-masked system material, not a true spatially varying Gaussian radius. No blur of Apple's system keyboard, which is outside the app surface. Liquid Glass uses documented public `.glassEffect` for the composer shell and menu/track on iOS 26. No claim of identical refraction/morph to ChatGPT.
- System photo/file/camera UI differs from the reference's custom UI. Attachment management strip is an approximation; no full-screen preview/editor. Voice retains draft/attachments but no dictation/transcription. Keyboard and safe area coordination must be verified physically. Some labels/errors are still English; very large Dynamic Type and landscape need QA. `NativeComposerHost` is recommended for integration.

See `Docs/Reference-QA.md`. Do not tag 1.0 or replace production UI until actual iPhone comparison and build pass.

### Native glass integration (0.3.1)
On iOS 26+ with the iOS 26 SDK the composer surface uses Apple's `glassEffect(.regular.interactive(true), in:)`, rather than an opaque custom fill. Reduce Transparency and earlier OS releases retain accessible fallback surfaces. `NativeComposerHost` can report actual docked keyboard visibility; host apps own system tab bar visibility. Optional `onFiles` routes imports to an existing host importer. `useSystemModelMenu` enables discrete model selection. `privateInput` and `inputLocked` retain the earlier Kelvin privacy and request safeguards. iOS visual verification is still required.
