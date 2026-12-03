# Kelvin Native Experience 3.0 — Block 02: Living Intelligence

Sequential source update: apply after `kelvin-update-native-experience-block-01.zip`. This is a source checkpoint for Apple-platform QA, not a signed binary or a completed production acceptance.

## Integration
- iOS Tasks → Agents uses a native SwiftUI gallery/list, agent editor, chat, dictation/read-aloud, and engineering controls instead of the Agents WKWebView. The existing Mac web frontend and Browser functionality are retained.
- Use the existing private HTTPS Studio origin and dedicated pairing credential from Keychain. Existing OpenClaw ownership/model/permission policies remain in force. Appearance and management use the existing adapter. Agent history is refreshed by polling; this is not token streaming or full-duplex voice. Some actions remain unavailable under the existing chat-only OpenClaw policy. Engineering approval/resume remains local to Mac.
- Native Forma uses nine shape geometries adapted from the embedded character sources; see the retained MIT attribution. This is not a complete port of every upstream animation. Main Voice uses the Forma presentation while retaining its existing transitions.
- ChatGPTUI composer and Markdown are reused. Validated `kelvin-card` JSON fences support local checklists, metric cards and charts; checklist interaction is local and cannot execute backend commands. Main chat streaming remains existing behavior. Not all original agent media/actions or localization strings have full parity. Existing My Kelvin settings remain available; a complete new personality editor is not included.

## Installation
1. Apply Block 01 first, then this ZIP with the existing repository unpacker (one update archive at a time). Preserve local changes and use a clean checkout for building.
2. Update the Mac runtime as well as the iOS build. Follow `docs/multi-agent/KELVIN-UNIFIED.md` and build the Mac distribution with `Kelvin/MacRuntime/Desktop/Install Kelvin.command`. The old running Studio process does not automatically adopt the new bundled server. Arrange a controlled stop of only Kelvin's own old Studio service and launch the updated one via Connections. Do not stop or reconfigure OpenClaw, rotate pairing credentials, or expose the private HTTPS route. The old server lacks the new API; the iOS client reports incompatibility. Verify that the new service is actually serving the route.
3. Build iOS using the unchanged Xcode/TestFlight configuration, then open Tasks → Agents with the existing authorized pairing. Check read/create/edit/chat and engineering operations only on authorized test agents. Verify errors and disconnected states, keyboard and navigation, Voice, and cards in both themes on iPhone 11/13 mini. Check Mac Intel build too. No live Mac state was modified in preparing this patch.

## Validation in Linux
- Kelvin Engine: 129 tests passed.
- MultiAgent Python suite: 87 tests passed, including authorization and management regression tests.
- Extracted response-card parser: 11 accept/reject tests passed. Extracted shape geometry: nine shapes, 96 finite bounded samples each.
- Modified Swift files parse; git diff whitespace check passed. Full Apple SDK SwiftUI compilation, full ChatGPTUI dependency-backed tests, visual fidelity, live OpenClaw/Gateway and physical-device tests are not confirmed. No actual service credentials or live provider calls used in these tests.

## Remaining acceptance
Apple builds and device QA; complete upstream character motion parity, agent streaming/full-duplex voice and unsupported attachment/action flows where supported by runtime; localization and complete personality editing; real Mac metrics and final connected experience in Block 03. Do not present unsupported capabilities as working. This patch is not a claim that the full Block 02 Definition of Done is accepted.
