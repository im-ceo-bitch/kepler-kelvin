# Kelvin Live Intelligence — cumulative source checkpoint 03 (engineering, not release)

Apply this cumulative patch to the original `kepler-kelvin-main 2.zip`; do not layer it on checkpoint 02. No production ZIP is emitted. N.E.K.O. snapshot is still the user-supplied archive; no upstream code has been started.

## Changes after checkpoint 02

- Audited `config/network.py`: N.E.K.O. owns ports 48911–48916 by default; old relay default 48912 collided with its memory service. New TLS relay default 49021; explicit conflicting ports are rejected. Native endpoint hint updated.
- Audited `utils/language_utils.py`: accepted upstream codes are zh/en/ja/ko/ru/es/pt. Uzbek/Turkish are **not** supported in this pinned upstream. Removed false language choices from the isolated live client only; normal Kelvin language options remain unchanged.
- Fresh upstream staging now seeds a standalone Kelvin character using the upstream characters.json layout and a fixed, non-personal Russian-first system prompt. This is not a security control, not proof of effective provider behavior, and does not import Kelvin memory. No original N.E.K.O. or Kelvin profile is overwritten.
- Native engineering UI: opt-in AVFoundation sampled camera on iOS/macOS, no recorded file/audio; selected-display sampled screen on macOS (ScreenCaptureKit); target cadence ~2.2s, one visual frame pending, max JPEG 1.4MB, scale 960px. Live visual revocation closes the whole voice session; no new frames enqueued thereafter. Relay asks upstream to invalidate visual access on disconnect, best effort, tested against a synthetic upstream. Frames already sent cannot be recalled; upstream/provider retention is not controlled. Existing manually selected snapshots remain. iOS full-device screen sharing needs a separately reviewed ReplayKit broadcast target and signing configuration; not implemented here.
- Existing iOS task start returns the exact local remote journal UUID. The engineering UI observes only that record while conversation continues. It displays generic status, never sends raw task results to N.E.K.O. User may explicitly share status with the configured voice provider. Mac uses the existing local CLI; a response is not evidence of an external effect. No automatic replay or cancellation of the independently authorized task. Spoken command recognition/automatic tool proposal and automatic reports remain incomplete.
- Added Mac preflight script (read-only). No installer, credential access or service starts.

## Verification

- Swift package on Linux x86_64: 126 tests passed. Native Apple UI/audio/camera code excluded from Linux type checking.
- MacRuntime regression tests: 108 passed under `/usr/bin/python3`. The virtual-environment Python initially failed the companion HTTP startup test on both the original archive and changed tree due to its environment-specific startup delay; unmodified suite passes under system Python.
- TLS relay and staging tests: 11 passed with synthetic upstream / fresh temporary storage.
- Swift frontend syntax parse for `arm64-apple-ios17.0` and `x86_64-apple-macosx14.0`: passed, **not an Apple SDK build**.
- Upstream hash and archive entry validation: 8642 entries, pinned extra source files verified.
- Existing signing, Bundle ID, CI, backend, memory, Vault, Instant Learning and OpenClaw remain intact. Only existing AppState remote submit return value changed; submission authorization and journal logic unchanged.

## Required next gate

Run `bash Kelvin/MacRuntime/Live/preflight-mac.sh` on the actual Mac. Before launching real N.E.K.O., use a dedicated non-admin test account or other reviewed isolation, no private data, and a chosen authorized provider with known costs and retention. The relay does not sandbox N.E.K.O. and never exposes its raw HTTP/WS. The full upstream pins Python 3.11; this execution environment only provides 3.13 and lacks Xcode. The pinned N.E.K.O. includes computer-control, persistence and outbound-network features; do not enable those on the user's production account. The character prompt is not an enforcement layer.

Engineering debug Mac build, only after environment check:
`bash Kelvin/MacRuntime/Live/build-mac-live.sh`
This builds the separate acceptance host, not the production application. iOS entry remains Debug-only. Do not upload to the release ZIP unpacker or TestFlight as production.

Remaining release blockers: isolated real upstream launch and dependencies (including Intel), provider credentials/configuration and real voice/character identity, provider output audio format/latency/barge-in, isolation/telemetry/retention enforcement, Apple SDK compile/sign and actual mic/camera/display checks, iOS full-device screen, full approved production UX, end-to-end voice-initiated OpenClaw and automatic safe reporting. Block 01 is not complete. Block 02 not started.

For previous engineering details see checkpoint 02 status in the preceding cumulative source patch.
