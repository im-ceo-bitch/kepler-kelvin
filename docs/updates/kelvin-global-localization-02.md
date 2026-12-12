# Kelvin Global Localization 1.0 — Block 02 (partial delivery)

## Delivered
This cumulative update contains Block 01 and the work completed so far on Block 02. The baseline is `kepler-kelvin-main 3.zip` (commit 04fd9a0eabe5ac446529be718d95cd9ee7aa41e3), with the previous `kelvin-update-localization-01.zip` applied before editing.

- Spanish (es), German (de), and French (fr) have been translated for every current English table key and all five InfoPlist usage descriptions. They are registered in both Xcode resource variant groups and the release allowlist. Together with English and Russian, five locales are available; the system default remains available.
- A conservative static scan of SwiftUI literals in `Kelvin/App` and a targeted Spyder identity audit added 42 missing keys to all five active tables (673 interface keys each). This includes the message review consent, device enrollment, identity recovery, and name operation statuses. Conditional SwiftUI identity labels now use `LocalizedStringKey` instead of runtime verbatim strings. Dynamic identity status text uses localized format patterns rather than concatenated English.
- The other ten target languages (ja, ko, ar, pt-BR, tr, it, hi, id, uz, uk) have 173 translated core UI keys each, in `docs/localization/drafts/<locale>.strings`. They are intentionally not packaged, registered or selectable; each still needs 500 interface keys and five InfoPlist translations. No English filler was inserted into these partial tables.
- The existing device-local language selection, Cloud wire compatibility, account, security policies, identifiers, signing, backend and CI settings are unchanged. The English source statements were translated, not independently audited as privacy claims.

## Verification performed
- Python localization checks: table syntax, duplicates, nonempty values, key parity, format placeholder parity, release registry, Xcode variant group children and region registration, direct app literal scan and draft exclusion.
- Swift Foundation localization engine checks, including actual five translated resource bundles, locale negotiation, migration, Cloud compatibility, number and object substitution, and fallback behavior.
- Existing CoreChecks; Swift syntax parsing of changed app sources; `plutil` lint of project and active resource files; archive integrity and existing updater simulation.
- No iOS SDK or Xcode is available in the Linux test environment: no signed iPhone build, TestFlight upload, native speaker review, RTL screenshots or on-device testing was performed. The static scan does not cover all dynamic strings, error messages, interpolations, system UI and Swift package resources. Do not treat dictionary coverage as verified complete screen-level localization.

## Remaining Block 02 work
Translate all missing keys and InfoPlist values for the ten drafts. Audit dynamic text and shared package components, review safety-sensitive text with qualified native speakers, verify the real app in each locale and then register/enable each complete language. Block 03 covers native RTL/typography and locale-specific dates/numbers/notifications/speech testing; Block 04 covers App Store metadata and screenshots.

## Local checks
```sh
python3 KelvinTests/test_localization_resources.py
swiftc Kelvin/App/KelvinLanguage.swift KelvinTests/LocalizationEngineChecks.swift -o /tmp/kelvin-localization-checks
/tmp/kelvin-localization-checks "$PWD/Kelvin/App"
swiftc Kelvin/Core/Domain.swift Kelvin/Core/Provider.swift Kelvin/Core/MemoryPackage.swift Kelvin/Core/ExecutionDomain.swift KelvinTests/CoreChecks.swift -o /tmp/kelvin-core-checks
/tmp/kelvin-core-checks
```

Upload only one `kelvin-update-*.zip` to the repository root at a time. This is a cumulative patch, not a standalone project. It is intended for the supplied baseline or that baseline with Block 01 applied; reconcile any other subsequent changes to the same files before uploading.
