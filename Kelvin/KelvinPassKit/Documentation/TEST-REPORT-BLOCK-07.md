# Block 07 — validation report

Base: user-provided `kepler-kelvin-main 6.zip` plus SHA-256-verified cumulative Block 06 archive.
Environment: Linux x86_64, Swift 6.2.1. Apple SDK and Xcode unavailable.

| Check | Result |
|---|---|
| SwiftPM Debug | 67 tests, 0 failures |
| SwiftPM Release | 67 tests, 0 failures |
| New intent/selection XCTest cases | 6, including 60 localized basic command assertions (four actions in 15 languages) |
| Native transfer regression driver Debug and Release | passed during Block 07 development (unchanged transfer implementation) |
| New private-document source wiring checks | 5 passed |
| App localization resources | 6 passed; 4 new UI keys across all 15 languages |
| Existing secure Vault source checks | 5 passed |
| Existing Kelvin ID wallet source checks | 6 passed |
| `swiftc -frontend -parse Kelvin/App/*.swift` | passed |

The SwiftPM tests include regression coverage of container parsing, cryptography, KUI, document sessions and Vault projection. New tests exercise selection scope, ambiguity, unrelated requests, recognized commands, language shortcuts, no-match, and metadata-only selection. Source wiring checks are static assertions, not a runtime network interception test or an Apple UI test.

Not verified: Xcode compilation/archiving, Apple SwiftUI runtime, actual Face ID/Keychain interactions, iCloud, provider traffic on real devices. No guarantee against iOS build failures is made.
