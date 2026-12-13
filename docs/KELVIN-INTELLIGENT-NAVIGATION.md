# Kelvin Intelligent Navigation 1.0

Base: kepler-kelvin-main, commit 8c6c91002cc5688316cc3874c3c5e68eec23cb33.

The existing three-tab shell now mounts the Pass discussion sidebar. The confidentiality statement is below the logo; the three destinations precede pinned and recent chats. A fixed footer holds New chat, local search and Kelvin ID. Search runs on device against the local conversation catalog and Vault credential summaries. Credential results open the existing protected native card. Long press supports pin, rename, archive/restore and delete (history only); previews contain only the title and protection label.

The active Pass screen now displays a selected local thread rather than a workspace-wide journal. Explicit New chat creates a fresh thread on the first successful exchange; switching threads restores that transcript. Older aggregated Vault journals remain intact as Previous discussions, not guessed into separate conversations. Existing standalone documents remain in Vault. Follow-up receipt resolution stays in the selected thread. The existing OpenAI text-review policy is unchanged: only the expressly reviewed text is sent, no prior messages or Vault values automatically. Naming uses local service recognition, credential metadata and bounded text rules; it is not a separate generative AI call. Private titles, pins, transcripts and archives are stored by the existing encrypted database and excluded from Kelvin Cloud conversation snapshots.

The root overlay uses linear finger tracking for menu position/opacity, no menu blur, reduced background blur, stationary underlying content, a fixed lower control area, and delayed search reset until the close animation has settled. Keyboard-driven opening waits until keyboard dismissal. No fourth tab, signing, backend or TestFlight workflow change. New sidebar strings are added to all 15 existing locales.

## Portable checks

From repository root on Linux with Swift and SQLite development headers:

```sh
swiftc -I Kelvin/Sources/CSQLite \
  Kelvin/Core/{Domain,Provider,MemoryPackage,ExecutionDomain}.swift \
  Kelvin/Sources/KelvinEngine/{Store,EncryptedMemoryDatabase,VaultItem}.swift \
  Kelvin/App/KelvinDrawerPhysics.swift KelvinTests/PassIntelligentNavigationChecks.swift \
  -o /tmp/kelvin-navigation-checks
/tmp/kelvin-navigation-checks
```

On macOS the same command can use the system SQLite module. Portable navigation tests, previous offline store, conversation foundation, native chat storage, core and localization/secure-polish checks passed during development. Swift frontend parsing passed for changed sources. The test cipher is a fixture only; this is not a production cryptography audit. Full Xcode type checking, simulator/device validation, frame-rate measurement, actual Face ID, Dynamic Type, and contextual menu visual verification require an Apple SDK/device. Individual conversation-specific biometric locks, collections and `.kelvinpass` file export are not introduced in this update.

## 1.0.1 — gesture and hit-testing correction

- The root drawer's existing simultaneous drag recognizer rejects touches originating in the lower 112 logical points plus bottom safe-area inset. This is a deliberately conservative exclusion around the native iPhone TabView bar and the open sidebar footer. The decision is latched for that drag; moving up into the page cannot transfer the touch to the drawer. The tab bar retains its own native interactions. The upper page keeps the existing horizontal opening/closing gesture and the menu button remains available.
- Primary destinations, pinned/recent/archived chat rows, Vault search results and expandable section labels use intrinsic-width labels instead of full-width interactive rectangles. Minimum vertical tap heights are retained for accessibility; the selected highlight and long-press menu follow the compact label. A separate transparent dismiss surface sits behind the scroll content, extending to the full viewport when history is short, and behind the footer gaps. The trailing dismiss target is unchanged. Scroll and actual buttons retain priority over the dismiss surface.
- Regression checks exercise three tab slots, both directions, safe-area boundaries, compact landscape geometry, RTL, normal page opening, vertical scroll rejection and closing. Existing conversation checks also pass. Swift syntax was checked on Linux. Native SwiftUI hit-testing, physical iPhone gesture arbitration, and frame-rate behavior still require Xcode/iOS testing; the bottom exclusion is not a measured native UITabBar frame.

The 1.0.1 ZIP includes the 1.0 update plus these corrections so that either the original supplied repository or the already-applied 1.0 files can be updated. No GitHub workflows, signing, or backend configuration are included.
