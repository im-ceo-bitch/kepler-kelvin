# Kelvin Voice First — cumulative source review

Base: `kepler-kelvin-main 8.zip`, commit identifier in ZIP comment `0199453eed77e3c5a25fa4cb2518a6accde5bee4`.

## Implemented source changes
- Native SwiftUI TabView and NavigationStack toolbars; system glass/glassProminent button styles on iOS 26+, native bordered fallback on iOS 17–25. Existing gesture drawer, sessions, pins, branching and archive are retained. Static introduction and Discovery questionnaire are removed from the active UI.
- First launch (including the first launch of this redesign after an upgrade) opens a full-screen Voice First experience; greeting uses Apple text-to-speech without requiring microphone permission. Recording requires consent and on-device recognition. Local replies auto-submit after detected silence; an external model requires explicit transcript confirmation. Text, captions, language selector, mute/stop and manually triggered interruption are available. Existing memory learning remains opt-in and reviewable.
- Native speech prosody and Forma state selection respond to bounded text cues and user voice preferences. This is not a neural emotional voice or unrestricted conversation. The local Basic reply is deterministic; existing imported local model and external model paths remain available.
- Tasks: clean overview, active model/remote work and saved results; existing local task configuration and journal moved into a tool sheet. Existing remote execution restrictions remain intact.
- Vault: device-owner authentication at entry, category grid, search, protected item controls, local PDF/PNG/JPEG import and in-memory preview. Documents are encrypted with AES-GCM under a workspace-specific Keychain key, file protection on iOS, backup exclusion, 10 MB per file / 50 documents per workspace. Keys and documents are not automatically sent to model prompts. Stored provider credentials remain in the existing Keychain broker and are managed separately. Authenticated document listing decrypts each file for summary; optimize for larger libraries later.
- Services: OpenAI, Anthropic, Gemini supported by existing native catalog with protected manual setup, official provider links, model discovery and saved-access indicators. Telegram shows real BotFather link and clear unavailable linking status. Existing advanced settings remain available. Profile has voice preferences, privacy, workspace and memory entry points.

## Validation
- `swift test --package-path Kelvin`: 75 tests, 0 failures (Linux, portable engine). Includes new conversation/humor and document validation tests.
- `swiftc -frontend -parse Kelvin/App/*.swift Kelvin/Sources/KelvinEngine/*.swift`: passed syntax parsing; this does not type-check SwiftUI or Apple-only branches.
- `python ci/verify-orientations.py Kelvin/Info.plist`: passed.
- `python ci/verify-release.py`: passed static project check with a temporary local git index; actual signing not checked.
- Xcode project, Info.plist, entitlements, release workflow and backend unchanged.

## Release blockers / not implemented
- No Xcode SDK or iOS simulator on the Linux execution host; no iOS build, TestFlight upload, visual comparison, Face ID/Keychain runtime validation or real microphone testing. This is a cumulative implementation archive for engineering review, not a verified release.
- Full semantic local model available on every first launch, expressive neural voice, actual laughter and acoustic emotion detection, true duplex barge-in, and high-quality language support (especially Uzbek/Turkish) are not delivered. Basic is a bounded offline implementation; native TTS voices depend on installed assets. User-triggered mic interruption only.
- Account OAuth/subscription linking, automatic Gemini browser setup, official and personal Telegram linking, dynamic catalog of all OpenClaw models, provider original logos, browser observation and Live Activities are not delivered. Existing manual credentials and restricted gateway paths are preserved. No fake success or simulated execution is shown.
- Vault agent-mediated retrieval/use, per-document authorization to external providers, and a complete privacy audit are not delivered. No cloud sync for the new documents.
- Main surfaces redesigned; advanced settings and some nested views still use native forms/lists. Visual parity with all prior prototypes requires real device QA.

## Device acceptance checklist
1. Build on Xcode 26.6 using the existing shared Kelvin scheme; do not change signing. Install on supported iPhone.
2. Cold launch: hear greeting before mic permission; deny permission and type; allow on-device speech; send local turns; check mute/end, captions, language, audio interruption and background shutdown.
3. Verify native tab bar and toolbar on iOS 26+, iOS 17–25 fallback, dark/light, Dynamic Type, landscape, iPad, drawer, switching and active chat cancellation.
4. Vault: cancel auth; unlock; add password and PDF/image; search, reveal, lock, background, return; confirm workspace isolation and no backup. Verify corrupted documents fail closed. Verify credential access does not expose keys in chat.
5. Check provider model fetch with a valid key, denial/error and persistence; switch model in a new session. Verify local-only chat remains local.
6. Prepare existing local task, approve/stop, view real outcome; check restricted remote tasks. Verify unavailable automation is never displayed as successful.
