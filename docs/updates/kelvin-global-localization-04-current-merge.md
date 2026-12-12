# Localization 01–04 / current Private Intelligence merge

Inputs: kepler-kelvin-main 3.zip (ancestor), kepler-kelvin-main 4.zip (target), kelvin-update-localization-04.zip (cumulative overlay). Apply this merged overlay only to the current target (or a revision verified compatible with it), not to the ancestor. No prior localization overlay is required. The updater overwrites files; it does not perform a Git merge itself.

- 26 changed paths in target relative to ancestor; 10 intersect the old overlay. Four of the intersecting files merge automatically; six require conflict resolution or dictionary merge.
- `KelvinApp.swift`: preserve explicit local Vault metadata editing and private exchange restrictions; localize displayed messages. Do not restore stale edit-reply code referring to obsolete variables.
- `KelvinDirectSIWC.swift`: preserve the local classification path (`model: nil`) instead of reintroducing the old verified-model gate; retain native composer changes.
- `KelvinIdentity.swift`: retain revocation via logout, account-bound fresh authentication, Apple authorization code and persistent cleanup; apply localized management prompts at the actual authorization calls, not at logout.
- `KelvinSpyderIdentity.swift`: retain hidden recovery phrase after confirmation, cleanup, local device forget, and finality handling; apply LTR to displayed technical identifiers and localize notices.
- `KelvinRoot.swift`, `KelvinVaultItems.swift`, `ExecutionDomain.swift`, `CoreChecks.swift`: three-way merged.
- Preserve all previous 691 localization keys per language; add 49 keys for target changes, including newly detected literals and dynamic messages. 740 keys x 15 languages; 5 permission strings x 15. Translations are AI-prepared; native-speaker review is pending. Static coverage is not complete runtime UI coverage.
- Backend, database migration 0006, workflows, new Private Intelligence documentation and all other files not included in the old localization overlay are unchanged.

Validation: portable core and localization executables, Python resource checks, current SIWC/HTTP, iCloud and settings regressions, backend identity tests (43), Swift syntax checks, Xcode project plist lint, and actual updater script replay. Added three merge-specific static tests. Xcode archive, signing, real iPhone runtime, live backend deployment and native-speaker review were not performed.
