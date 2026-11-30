# Design Block 01 — build 003 / design integration candidate

Base: user-supplied cumulative `kelvin-update-002.zip` (engineering 001). Local branch `design/block-01`. No live repository or Apple developer access. Build 3, version 0.1.0. This archive is cumulative, but must not overwrite a newer engineering revision. Verify the current repository first. The existing unpack workflow is unchanged. The app entry point, AppState, entire engine, encrypted store, Vault, Core, and all app icon assets remain byte-identical to 002. No entitlement, signing, bundle ID or deployment target changes.

## Implemented in this build
- Home: approved Forma geometry remains unchanged (F01, 133% eyes, 71 center spacing). Compact presence when composing; cleaner hero without provider metadata. Home and composer no longer duplicate model setup affordances. A new conversation is persisted only when its first message is submitted.
- Conversation: contextual title and workspace in header, existing encrypted history and real requests; search retained. Composer shows the actual input limit (24,000 UTF-8 bytes for up to the last 11 stored messages plus the new message) before sending. It does not truncate history or modify the engine. Voice is the primary composer action when empty; send replaces it when text is present. Stop continues to call AppState.stop; remote cancellation is not guaranteed.
- Markdown subset: headings, paragraphs, lists, quotes, fenced code, bounded tables, inline formatting and copy actions. Parser preserves unsupported text, never executes HTML, and does not load remote images. Table limit 12 columns / 100 rows; overflow remains text. No rich media support.
- Workspace: native selection sheet, active context indicated, switching calls existing AppState; unsent draft confirmation in workspace selection. Existing workspace creation, configuration, memory, Vault and Activity remain available. No new unencrypted persistent conversation metadata.
- Onboarding: four skippable steps, backwards navigation, explicit local device/provider and privacy explanation, real Connections setup route. No new permission requests, account assumptions, or invented interview results.
- Voice: truthful availability sheet (no live audio capture), native presentation contract with transcript toggle, mute state, end/return callbacks, optional interrupt callback only when supplied. Actual audio engine not available in base 002. Keyboard dictation remains a system feature, not Kelvin live voice.
- Motion: success expression uses a curved eye shape; idle silhouette and eye geometry, original adaptive appearance, reduced-motion support and inactive-scene pause preserved.

## Block 01 status / engineering handoff
This is an integration candidate, not a claim of complete Block 01. Required real contracts: voice session (audio magnitude, state, transcript, mute/end/interrupt), encrypted conversation CRUD (pin/rename/archive/delete), actual attachment support, model configuration persistence and complete first-use interview. Do not substitute UI-only fake tasks or persist private conversation metadata outside the engine. Real provider failures and status are displayed; no claimed online telemetry. Existing AppState is unchanged. UI remains English as in base 002.

## Verification and install gate
Executed in Linux: 8 existing Swift package tests, 4 existing Core tests, 9 standalone message-layout tests, Swift parser for all app files, project property-list lint, original ZIP unpacker smoke test, and byte comparisons of unchanged files. These tests do not type-check SwiftUI against Apple SDK or verify native rendering, accessibility, Keychain runtime, provider requests or TestFlight. Required Mac check: `xcodebuild -project Kelvin.xcodeproj -target Kelvin -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`; then run on iPhone 11 and 13 mini. No Apple signing modifications.

Regression scenarios: first-launch skip/back/finish; no model setup and configured model; send with empty, valid, multibyte, over-limit prompt; long existing history; stop during active request; sidebar keyboard behavior; new chat does not create blank records; workspace switch and keep/discard draft; memory and Vault flows from base; text/code/table and large Dynamic Type; light/dark/system; reduce motion; voice availability does not activate microphone.

Parser test command from repo root:
```
swiftc Kelvin/App/KelvinMessageLayout.swift docs/design-tests/main.swift -o /tmp/kelvin-layout-tests
/tmp/kelvin-layout-tests
```

Changed from 002: `Kelvin/App/KelvinRoot.swift`, `Kelvin/App/KelvinDesign.swift`, `Kelvin/App/KelvinMessage.swift`, new `Kelvin/App/KelvinMessageLayout.swift`, `Kelvin.xcodeproj/project.pbxproj` (source reference and build only), `docs/design-tests/main.swift`, this release note.
