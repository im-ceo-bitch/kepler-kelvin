# Kelvin Unified Final — Pass Experience 1.0 + Intelligent Navigation 1.0.1

## Inputs and scope
- Current repository: `kepler-kelvin-main 3.zip` (656 recovered regular files). ZIP central directory is truncated; all 761 available local records were decompressed and verified against their stored CRC32 and lengths; 702 complete central records were also checked. This does not prove completeness beyond the recovered data.
- Common base: `kepler-kelvin-main 6.zip`.
- Cumulative previous patch: `kelvin-update-pass-block-10-final.zip` (121 files).
- Three-way merge: 19 overlapping files; all three Swift files merged, with three conflicting hunks resolved manually; 15 localization dictionaries and coverage report merged. 884 unique interface keys in each locale, 5 permission keys unchanged.
- Existing files replaced: 30; new files: 93; unchanged current files: 626; archive: 123 files. No deletions.

## Resolutions
- `KelvinApp.swift`: retain private conversation catalog, selected thread and persistence, while applying document authorization and transfer changes.
- `KelvinDirectSIWC.swift`: retain chat length limit, navigation blocking and cleanup; add document sheet to the navigation-blocking predicate and clear it on thread change. Local document commands are intercepted before provider calls.
- `KelvinRoot.swift`: keep current sidebar implementation, three tabs, keyboard deferral, compact hit areas, and drawer gesture policy; integrate external document viewer and ID Pass Center.
- Localization: merge by key with current values retained when both sides change the same key differently. No new-key conflicts detected. Comments/order normalized; translations unique to either branch retained.
- `KelvinDrawerPhysics.swift`, `KelvinDrawerShell.swift`, `KelvinDesign.swift`, `Domain.swift`, `Store.swift`, navigation tests/docs and CI workflows are byte-identical to the current input. No change to signing entitlements or backend configuration.
- Added three static integration regression tests and navigation executable checks to existing non-deploying preflight script.

## Verified in this run (Linux Swift 6.2.1)
- KelvinPassKit: 73/73 Debug and 73/73 Release.
- Python repository regression suite: 64/64, including three new unified navigation checks.
- Native transfer Debug and Release: passed.
- Current Intelligent Navigation executable: passed (thread storage, pin/rename/archive/delete, search, isolation, cloud exclusion, TabBar and drawer gesture policy).
- Swift frontend parsing of app files, plist/project/entitlements/privacy lint, orientation check and 64 local project path references: passed.
- Localization parity and placeholder types: passed via regression suite.
- Original unpack workflow: verified separately against a clean copy of recovered current snapshot.

## Release restrictions
This is a merged release candidate, not a signed iOS build. Xcode/Apple SDK is unavailable here. SwiftUI type checking, actual gestures and hit testing, iOS file association, Face ID, Keychain, iCloud and signed TestFlight need device/Mac verification. Original Block 10 limits still apply: PBKDF2 Apple profile pending Argon2id vendor integration; independent crypto audit, Quick Look extension, macOS target and live website publication not complete. Use test data until those checks are done. No guarantee of a failure-free TestFlight build.

## Installation
Use only `kelvin-update-pass-unified-final.zip` in repository root (not the previous Block 10 ZIP). Apply only to a checkout matching the current input or after reviewing subsequent changes. Existing unpack workflow replaces files, not merges them. After successful unpack, run the normal TestFlight workflow. To verify locally: `bash KelvinTests/verify_kelvin_pass_release.sh --portable-only` or `--apple-archive` on a Mac with the required SDK.

## Expected SHA-256 for the 30 current files replaced by this patch
If any of these files differ on your branch, stop and review the newer edits before applying the ZIP.

`83a12dddac38df6fe278201f0afb710f759532f5afa3e1e7104783918d6bb6a7`  `Kelvin.xcodeproj/project.pbxproj`  
`c7658a2880388d7efe639b1239df41f068c9f620f0aca1feacf6ebbdb8cb1766`  `Kelvin/App/KelvinApp.swift`  
`788713dc3ba8aba7bf880bc7f7e2cba94ec412f8cfa07e2e4c8baef2159dbbf9`  `Kelvin/App/KelvinDirectSIWC.swift`  
`42cf29f4f2eaab5dae220cb6ce5e3a4e313b9137d9e856678d7e79337ec1b00f`  `Kelvin/App/KelvinIdentity.swift`  
`3281e19ca9d68edf38218b25bd5063fb460b706a88b9e885770c8a23ae30c9b4`  `Kelvin/App/KelvinRoot.swift`  
`d28019610c949846a452b6ce63ba9924f0bc54802ff4e278632f91dddf3a662b`  `Kelvin/App/KelvinVaultItems.swift`  
`7f98703b71fe2016b33c38e33a14814069aea66fcb0f7986a884ce5eed802c42`  `Kelvin/App/ar.lproj/Localizable.strings`  
`faa07364d21781375721e49774388a123bc004b220b5641c3989b30c45781baf`  `Kelvin/App/de.lproj/Localizable.strings`  
`8e4a9b90304aa753773f3422a29a91bf8a9fb37deaa2e4354b2c7aa3bc7a213a`  `Kelvin/App/en.lproj/Localizable.strings`  
`c9b0c1a5e8c710e86e4e3c6a851b12c2fe18351df7de8bf2f6c5a2e30614121e`  `Kelvin/App/es.lproj/Localizable.strings`  
`eca02f0ead8be933844abacdd3bfb6899f062a43cdbdb2d499d1d46222b3e14b`  `Kelvin/App/fr.lproj/Localizable.strings`  
`965694bdb980d67239d0d28e5a80d223230c456bf52fc4328ec4b6ec8d7871c1`  `Kelvin/App/hi.lproj/Localizable.strings`  
`1c7646b3f77b3d5b324b367c8d0ff75c389d996147f2d6fc6ea7917cef01c4e5`  `Kelvin/App/id.lproj/Localizable.strings`  
`01fb868f5b685d092bbcfab5029af0a3ff6ddd42a2db24feeb6f6ed7c04ec1fc`  `Kelvin/App/it.lproj/Localizable.strings`  
`06fec60857f39f5c1d7457a0754af310fbb4febe1e5f65e8caad50e1f98c9472`  `Kelvin/App/ja.lproj/Localizable.strings`  
`ca44fc4f965dfdd7e9050b94c392e6b177b69cb666d62839b42b9b7f7c4962d2`  `Kelvin/App/ko.lproj/Localizable.strings`  
`c6d306698df11e634765d64f24006d807ce7169584e6b5d2dc6054d03bbff2bd`  `Kelvin/App/pt-BR.lproj/Localizable.strings`  
`ff4799d4db3a6661b1ec0fa33d6fd368c88debfb44dd6b2137c011081e3416cc`  `Kelvin/App/ru.lproj/Localizable.strings`  
`9161ed5ec806467f8c2f1ea320ae103fc4916b0fb1438d0a2dd57513e99fa95f`  `Kelvin/App/tr.lproj/Localizable.strings`  
`83be17b20d251bbbf9298e4a0398df8ca25b4fd1b3c01d336f8b4f49f5b55f5d`  `Kelvin/App/uk.lproj/Localizable.strings`  
`e9220df5e0a4ce998fb3efa8db32efcc1238e85a324b03ba1baa4f9f0344616c`  `Kelvin/App/uz.lproj/Localizable.strings`  
`e1bd32aa3fb01cf6f859ca97d3ad6717929eb1e3af1dcbd17e741802b843aa6f`  `Kelvin/Info.plist`  
`6d7fca2ba1c01a65e5f2774f359bef93ceb2c7f2182093bb4da151574e5d4f17`  `Kelvin/Sources/KelvinEngine/AppleVault.swift`  
`80875aab41b349fb706b7b121a6e7b6231542230cfd8ae5148fb40511b9a6016`  `Kelvin/Sources/KelvinEngine/VaultItem.swift`  
`d34e486e6cff31dfb19c130489009f5654cb697e6570b09e1962d5d2a2c82493`  `KelvinTests/IDTransferFixture.swift`  
`9a709a0f2c1573edd77f0286892bdfefc91885648a5f3b8ba21cca9d6064278f`  `KelvinTests/PassDocumentChecks.swift`  
`b1f4b05c97f2a21f8cf47afc0d93bf64aa2eb37fd79e931b7e84c643800668a5`  `KelvinTests/test_direct_siwc.py`  
`f5e90b2aba7dbf28b2d0c4d996b7383e5e3e4665f2bc46562b01646f9ddefa62`  `KelvinTests/test_id_transfer_crypto.py`  
`5c80d61a5b187987312245c60cfc44666a3c91ad2fbb34f3818a03ef55d9d2aa`  `KelvinTests/test_pass_secure_polish.py`  
`3cb568830b14cad63c37a906a0c4d972a1f26cf3e955c2eac5fa5783b096f4ca`  `docs/localization/coverage.json`  
