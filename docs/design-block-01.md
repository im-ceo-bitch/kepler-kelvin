# Kelvin — Design Block 01 / native foundation on engineering 001

## Scope and release status
This cumulative archive is based on the supplied engineering update 001, not a live checkout. Local development branch: `design/block-01`. The original AppState, ArchiveDocument and KelvinApp entry point remain byte-identical. No engine, OpenClaw, Vault, store, networking, memory schema, signing, entitlement, or bundle identifier changes. Only the iOS/iPadOS app presentation and its resources are changed. Build number 2; marketing version unchanged (0.1.0). Do not apply on top of a newer engineering revision without merging UI changes against that revision.

This is the native implementation of the available foundation, **not a completed Design Block 01 or production build**. UI is English, matching 001 and the approved prototypes. No remote repository or Apple Developer account was accessed.

## Design
- Presence F01 silhouette: 240×240 reference geometry, eye scale 1.33, center spacing 71, y=115. System appearance by default, selectable Light/Dark. Wordmark 01 uses the system sans-serif approximation; no final custom outline font. Icon: opaque 1024px light, dark and tinted assets. No corners baked into icons.
- Home with centered Forma, time-of-day greeting, composer and compact header; sidebar with workspace, conversation search/history and control sections; iPad regular-width persistent sidebar. No fixed tab bar.
- SwiftUI forms and sheets, text scaling, accessibility labels, 44pt controls, keyboard-aware layout, native Reduce Motion preference. Animation refresh is capped at 30 fps and pauses when inactive. Shape, eye movement, expression, blink and simulated-free audio input contract. Only actual request state is used in production. Sixteen expressions available in the reusable view and debug preview.
- Conversation history and new sessions use existing encrypted store via AppState. Message rendering supports inline Markdown and fenced code blocks; full rich tables/media not included. Stop cancels the local request, not guaranteed provider execution.
- Native Connections, Vault, Memory, Workspaces, Personal and Activity pages use existing methods; export warns about unencrypted archive and import retains original checks. Model configuration remains session-local by workspace, not a new credential or persistence layer. Workspace switch clears draft and secret field; context switches are blocked while a request or store operation is in progress. Provider configuration is independent from Vault provider selection. All stored titles are unchanged; display titles can derive from the first message.
- Intro is skippable and does not request permissions. Voice presentation is a reusable SwiftUI surface accepting real session status/audio/transcript and action closures, deliberately not wired to a fake voice engine. Attachment/voice affordances explain current limitations. No simulated browser, telemetry, task scheduler, online status, or agent action.

## UI contract for engineering
`KelvinPresence(expression:animated:audioLevel:)` is visual only. `FormaExpression` includes the 16 approved UI states. Root maps `AppState.busy` and actual terminal request statuses to thinking/success/error/idle. `KelvinVoiceSurface(expression:status:audioLevel:muted:transcript:toggleMute:end:returnToText:)` expects real engine values and actions; no audio permissions or transport are implemented here. `RootView` uses existing `AppState` calls and properties unchanged. UI preferences `kelvin.ui.appearance` and `kelvin.ui.introductionSeen` only. No secrets stored in UserDefaults.

## Remaining dependencies
Real voice, attachments, autonomous task execution, pin/rename/archive/delete conversations (store API missing), Discover workflow, Browser, remote infrastructure, service integrations, full rich result components, native platform targets outside iOS/iPadOS. No invented implementations. Full onboarding interview also needs functional support. Further native UI integration requires the corresponding real engine contracts.

## Verification
- Linux: existing Swift package tests 8 passed; Node Core tests 4 passed.
- Swift parser accepted all app Swift files; Xcode project property list validated; archive and app icon dimensions checked. Swift parser is not Apple SDK type checking.
- Apple SDK, simulator, Xcode, TestFlight, device accessibility and runtime rendering are unavailable in this environment. Required next check on Mac: `xcodebuild -project Kelvin.xcodeproj -target Kelvin -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`. Test small iPhone, keyboard, sidebar, workspace isolation, actual provider chat/cancel, Keychain save/remove, memory edits/export/import, Dynamic Type, VoiceOver, Reduce Motion, light/dark icons. Do not claim device verification before running these.

## Changed files
`Kelvin/App/KelvinApp.swift` (temporary RootView removed only), `Kelvin/App/KelvinRoot.swift`, `Kelvin/App/KelvinDesign.swift`, `Kelvin/App/KelvinMessage.swift`, `Kelvin/App/Assets.xcassets/**`, `Kelvin.xcodeproj/project.pbxproj` (source/resource membership, app icon name, build 2), this document. Original README and engineering documents retained unchanged.
