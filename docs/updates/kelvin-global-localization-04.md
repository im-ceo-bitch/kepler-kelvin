# Kelvin Global Localization 1.0 — Block 04 (Native Experience)

Cumulative overlay of Blocks 01–04 for the supplied baseline. This is source implementation and static/Foundation validation, not completed native device acceptance.

## Delivered
- Keep the selected resource language independent of the device region. Format displayed dates, times, selected counts and file sizes via Foundation using the interface language plus current device region; refresh on locale changes and app activation. Raw IDs, timestamps and stored byte counts are not modified.
- Arabic: retain the existing logical leading/trailing overlay navigation; reset an interrupted overlay drag on direction change. Native UITextView placeholder now follows the logical leading edge in RTL, and UIKit direction updates when the app language changes. Directional navigation chevrons use SF Symbols' semantic forward symbol. Recovery phrases, technical IDs, public pairing keys and code block scrolling have explicitly LTR presentation without rewriting text. Ordinary user secrets are not forced into a different script.
- Long German/other settings labels: adaptive horizontal/vertical layout, multiline fallback and larger accessibility sizes; remove negative tracking for Arabic, Japanese, Korean and Hindi. Native composer placeholder height follows preferred body font; rich response default fonts use Dynamic Type styles.
- Voice: prefer an available regional voice/recognizer variant in the selected language, then another variant of that language if needed. Do not silently speak with a different-language voice. If no synthesis voice exists, show an app-localized warning. Dictation remains on-device only in Kelvin; unsupported on-device languages produce a translated warning rather than enabling the network. Language changes cancel ongoing speech and invalidate dictation via the existing context mechanism when its speech locale changes. Actual recognition and synthesis availability depend on the OS, installed voices and hardware.
- Host-provided localization for built-in NativeComposerKit error chrome (both Chat and Vault) and selected rich-response accessibility labels. 18 additional interface keys per locale, 270 new values across 15 languages; 691 UI keys per language (10,365 values) plus 75 permission strings. OS-supplied error descriptions can still use the device language; no claim that all dynamically generated strings are translated.

## Verification performed
- `python KelvinTests/test_localization_resources.py` (six tests: dictionary parity, formatting parameters, Xcode registration, coverage, conservative static UI key scan, package error key/host wiring checks).
- `swiftc Kelvin/App/KelvinLanguage.swift KelvinTests/LocalizationEngineChecks.swift -o /tmp/kelvin-loc04 && /tmp/kelvin-loc04 Kelvin/App`: Foundation language/region/voice selection, dates and numbers in all 15 languages, real bundle lookup, preferences, fallback and Cloud compatibility.
- Existing CoreChecks (six core checks plus Vault receipt and bounded semantic-selection regressions).
- iOS-target frontend syntax parse of changed Swift files (not an iOS SDK typecheck); plist lint for project and 30 resource files.
- ZIP integrity and repository's own unpack script on original baseline and baseline + Block 03.

## Device acceptance still required
1. iPhone 11 and 13 mini: Arabic drawer open/close from right edge, interrupted gesture, RTL composer typing and attachment menus, LTR code/ID display, VoiceOver order, preserve draft/chat/account when switching languages.
2. German and Russian long labels: normal and accessibility text sizes; portrait and landscape where supported. Japanese/Korean IME composition, Hindi/Arabic glyph shaping, mixed-direction content and code copying unchanged. Confirm no clipped controls or labels; package-only custom model-selector geometry and every screen are not certified RTL.
3. Verify dates, time, grouping, decimal marks, file sizes with different device regions and app languages. Test locale-change refresh and time-zone/calendar behavior. Verify system permission dialogs using iOS app/system localization rules.
4. Test dictation with/without installed offline models, denied microphone/speech permissions, interruption and language switching. Verify no network speech fallback, and no silent different-language TTS. Test synthesis availability, VoiceOver and protected Vault operations. Native-speaker review required for all translations, especially security and privacy notices.
5. Build and sign in Xcode, then install TestFlight build. Linux does not provide Xcode/iOS SDK, simulators or physical devices. No iOS typecheck, signed build, hardware speech/gesture test, native-speaker QA or App Store readiness claim.

Bundle ID, signing, backend, storage/encryption protocols and CI configuration unchanged. Apply only one `kelvin-update-*.zip` at a time; reconcile overlapping independent edits first. Block 05 (App Store Global) remains outstanding.
