# Kelvin Global Localization 1.0 — Block 01: Localization Engine

## Scope
- Foundation-only language registry (15 target languages), explicit release allowlist, exact bundle-resource checks and English fallback for missing keys.
- English and Russian are the only released translations at this stage. No placeholder languages are advertised. The registry includes Brazilian Portuguese (`pt-BR`), Latin Uzbek (`uz`) and Arabic direction metadata.
- Settings > Language now offers System Default plus released languages. A fresh installation uses the first supported system language, otherwise English. Existing explicit EN/RU preferences are migrated. Language changes update SwiftUI's locale/layout direction without forcing root view identity changes. System preference refreshes on locale notifications and app activation.
- Language selection is intentionally device-local. The existing Cloud snapshot field still carries its legacy `en`/`ru` value, so language changes do not create cloud snapshot writes or require a backend deployment. Incoming snapshots cannot overwrite the local selection. Old clients keep their existing cloud language behavior. The legacy wire format remains unchanged.
- Native composer dictation labels and locale, TTS locale, Vault management authentication text and several local Vault receipts now use the engine. The model prompt accepts validated language codes beyond EN/RU. Dictation network policy, security rules and authentication policy are unchanged.
- EN/RU tables have 631 matching interface keys and five matching InfoPlist keys. iOS permission dialogs themselves follow the OS app localization, not necessarily the in-app override.

## Block 02 handoff
1. Audit untranslated hardcoded SwiftUI/UIKit/package strings and interpolated/plural strings; translate and review all released locales.
2. Create real `Localizable.strings` and `InfoPlist.strings` under the matching `.lproj` paths. Add both Xcode variant group references and knownRegions. Do not add language codes to `releasedCodes` before translations and tests are ready.
3. Run the checks below, then enable completed languages. Block 03 includes device-specific RTL, text sizing, date/number formatting, notifications and speech availability testing. Block 04 is App Store metadata/screenshots.

## Verification
Run from repository root:
```sh
swiftc Kelvin/App/KelvinLanguage.swift KelvinTests/LocalizationEngineChecks.swift -o /tmp/kelvin-localization-checks
/tmp/kelvin-localization-checks
python3 KelvinTests/test_localization_resources.py
swiftc Kelvin/Core/Domain.swift Kelvin/Core/Provider.swift Kelvin/Core/MemoryPackage.swift Kelvin/Core/ExecutionDomain.swift KelvinTests/CoreChecks.swift -o /tmp/kelvin-core-checks
/tmp/kelvin-core-checks
```
The new standalone checks are not automatically wired into the existing CI workflow (the ZIP updater prohibits modifying `.github`). Existing CoreChecks continues running in the current workflow. Linux Swift/Foundation and plist syntax checks do not replace a signed Xcode build or device testing. On iPhone/iPad verify language switching while keeping account, tab and open chat; system preference on fresh install; upgrade with existing Russian selection; cloud refresh after manual selection; VoiceOver, dictation, and Face ID prompt. No claims of complete UI translation or App Store readiness are made in Block 01.
