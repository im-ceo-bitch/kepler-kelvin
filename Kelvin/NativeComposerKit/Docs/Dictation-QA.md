# Dictation reference — 11.12.2026

Reference: ScreenRecording_12-11-2026 11-24-46_1.mp4 (82.635 s), IMG_0779.jpeg. Video not redistributed.

- 0–2 s: empty composer has plus / placeholder / mic; no disabled visible send circle.
- 2–14 s: inline recording, X / real waveform / square / accent send arrow.
- ~14–46 s: tapping waveform opens live transcription; existing words secondary, newest hypothesis tail accent; scroll follows text. No modal voice interface.
- ~46–48 s: square ends capture, transcript remains editable. Mic can restart without losing the draft.
- ~60–65 s: send while recording finalizes recognition, submits text using existing `canSubmit`/`onSend` pipeline.
- ~70–82 s: microphone also works while editing a message, including visible keyboard. Same NativeComposer, no separate voice screen.

Implementation uses public Speech + AVAudioEngine APIs, not audio-file upload, no fake waveform. The transcript accent represents the changing hypothesis tail rather than guaranteed recognition word timestamps. On-device recognition is required by default; if unavailable, report error. Explicit network opt-in permits Apple's service when local recognition is unsupported. Apple may impose session limits. No promise of uninterrupted long sessions. Finalization waits up to 1.5 seconds for the final hypothesis, otherwise preserves available words. Interruptions preserve partial draft and never send automatically. No haptic per word. Haptic system permission during recording restored on cleanup.

## Device checklist
- iPhone 11/13 mini, iOS 17 and iOS 26+; both light/dark. Check actual height/radius, keyboard movement, text wrap, hit targets, VoiceOver, Reduce Motion, and soft haptic strength.
- Permission granted/denied/revoked; missing plist keys (safe error); unavailable locale; network disabled; Bluetooth/headphones; phone call; app background; microphone hardware changes.
- Stop, cancel, send, tap wave, repeat mic, draft already present, edit existing message, attachment present, switch conversations during capture, rapid taps and denied submit.
- Confirm no duplicate text and no send on interruption or cancellation. Test direct send transition with NativeChatKit and host persistence. Apple SDK typecheck/build and device QA not performed here.
