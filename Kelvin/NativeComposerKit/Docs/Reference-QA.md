# Reference QA — NativeComposerKit 0.2.0
Reference: ScreenRecording_12-04-2026 23-08-47_1.mp4 (512×1106, 30fps, video duration ~111.97s). Not bundled because it contains personal media. Original recording remains the authority. Time references are approximate visual checkpoints, not measured animation curves.

| Time | Reference behavior | Test in demo |
|---|---|---|
| 0–9 s | Compact composer, focus, wider/taller shell, keyboard, tab bar | 10 consecutive focus/dismiss cycles; swipe keyboard down mid-transition; verify caret, no duplicate editor |
| 9–16 s | + menu from lower-left | Tap +, outside, + again, each row; verify alignment in dark/light and no stuck overlay |
| 17–22 s | Native file browser | Select/cancel, large file, multiple selections, import limit |
| 23–36 s | Camera | Permission denied/granted on real iPhone, cancel/capture |
| 37–53 s | Photos selection and attachments | Select 1/3/10, verify order, crop, removal, total data limits; system UI differs |
| 53–60 s | Attachment composer remains expanded | Type multiline, remove one/all, keyboard close/reopen, draft and scroll retained |
| 61–63 s | Recording row replaces actions; photos/keyboard stay | Grant/deny mic, waveform, stop, cancel, send, background/interruption; check temporary files |
| 64–71 s | Model selector over local blur, thumb follows finger | Slow drag and quick reversals, all stops, haptics, settle, outside tap, retains focus/attachments; keyboard blur not implemented |
| 75–78 s | Smaller attachment strip above blurred composer | Tap photo, scroll/delete, close, verify original draft/focus |
| 85–88 s | Keyboard dismissal with attachment composer | Swipe down, ensure no reset or jump, tab bar returns |
| 101–110 s | Send/stop and restore compact composer | Rejected send preserves draft; accepted send clears per policy; stop calls host |

## Gates
1. Xcode 26: clean debug and release build, iOS 17 fallback and iOS 26 path; app signing on device. Linux parser/tests are not a substitute.
2. iPhone 11 (375pt) and 13 mini (nominal 375pt) plus large phone: portrait, landscape, light/dark, Reduce Motion/Transparency, VoiceOver, large text, RU/UZ/EN keyboards and marked-text IME, external keyboard. Ensure no inaccessible modal state.
3. Record fresh screen video at the highest available frame rate; compare reference frames at corresponding interaction progress, not wall-clock offsets. Verify center/bounds of each control, safe area, no layout jumps, interruption/reversal, local blur, tab bar timing and selection/focus. Suggested initial tolerances for stable geometry: ±2pt; transition timing ±1–2 reference frames (33–67ms); adjust to match visual experience. These are proposed acceptance criteria, not measured results.
4. Instruments Core Animation / Animation Hitches and Allocations with 10 photo attachments. Target 60fps on iPhone 11/13 mini, 120fps where supported; confirm no sustained memory growth after 20 add/remove/cancel cycles. Record actual results rather than assuming FPS.
5. 1:1 requires resolving or explicitly accepting documented differences in keyboard blur, gallery and physics. No production sign-off yet.
