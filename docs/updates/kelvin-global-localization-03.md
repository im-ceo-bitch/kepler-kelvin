# Kelvin Global Localization 1.0 — Block 03 (Global Languages Expansion)

Cumulative update for the supplied `kepler-kelvin-main 3.zip` baseline and its Block 01/02 overlays. The previous five-block plan supersedes the numbering in earlier release notes: Block 04 is Native Experience and Block 05 is App Store Global.

## Delivered
- Completed the remaining 500 interface values in each of ja, ko, ar, pt-BR, tr, it, hi, id, uz and uk, using the existing 173-value draft as a foundation; added all five InfoPlist permission descriptions per locale. No untranslated English filler was used to populate missing entries. Product names and ordinary loanwords may be identical to the source by design.
- 15 locales are registered in both Xcode resource variant groups, knownRegions and the release allowlist. Existing device-local selection and English fallback are retained; the Cloud protocol and account behavior are unchanged. Portuguese targets Brazil and Uzbek targets Latin script; the existing canonical mapping also maps other regional variants to the available language.
- 673 UI dictionary keys and five permission descriptions per locale, 10,095 UI values plus 75 permission values. The prior ten draft files are pointer-only because the ZIP workflow overlays files and cannot delete stale paths.
- Extended the Python resource checks and Swift Foundation runtime checks for all fifteen languages. The coverage JSON is synchronized with actual resources.

## Verification and limits
Python checks cover release registry, Xcode registration, resource syntax, duplicate keys, exact key parity, format conversion parity, literal app key scan, draft exclusion and coverage report. Swift checks exercise locale negotiation, preference migration, Cloud compatibility, fallback, actual resource lookup and number/object formatting in all 15 locales. The existing CoreChecks and syntax parsing also ran; plutil validated the Xcode project and all 30 strings tables. The cumulative ZIP was checked with the repository's own unpack script on both the original baseline and the baseline with Block 02 applied.

This is complete coverage of the current dictionaries, **not** proof that every screen is translated or that the translations are ready for public release. Translations are AI-authored and not reviewed by native speakers. Security/privacy claims are translations of existing source copy, not a fresh audit of the implementation; review the exact behavior and wording before publication. Dynamic strings, system dialogs, Swift package resources, Arabic RTL gestures, long text layouts, speech availability, and date/number rendering require native UI/device testing in Block 04. No iOS SDK, Xcode signed build, TestFlight upload, or on-device tests are available in this Linux environment.

Upload only one `kelvin-update-*.zip` at a time to the repository root. Reconcile any independent edits to overlapping files before applying this cumulative overlay. Bundle ID, signing, backend, and CI workflow definitions were not modified by this block.
