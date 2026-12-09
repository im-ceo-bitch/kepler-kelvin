# Kelvin — Wallet Native Experience

Source baseline: kepler-kelvin-main 11.zip; visual reference: kepler-spider-main 9.zip (WalletTheme, NavigationOverlayKit, WalletRootView).

- Replaced the mounted ChatGPT screen with Kelvin-owned SwiftUI chat, settings and voice views.
- Copied the Wallet navigation overlay and motion sources into the existing Xcode compilation units.
- Adopted adaptive Wallet colors, 28 pt cards, 20 pt page inset, SF Symbols, native TabView and capsule action buttons; retained Kelvin's brand and five tabs.
- Preserved the existing accent storage key, ten existing accent choices and added the Wallet red as an optional eleventh choice. Black adapts to dark mode.
- Removed replica screen code from the app's Interface sources; the old filenames remain as comment-only placeholders because the existing unpack workflow copies files and cannot delete them. The compatibility module retains nonvisual state and the rich response parser/renderer, plus Kelvin-specific alternate icon settings. Upstream demo folders, historical documentation and unused assets are not part of the running app and are not physically deleted by this overlay.
- Existing engine, provider and backend code, bundle ID, signing and workflows are unchanged. Existing service panels use updated common styles; not all individual legacy panel layouts were rewritten.

Validation: Swift syntax parsing for all application/Interface sources passed. Standalone parser/motion validation passed if reported by the accompanying delivery. Full swift test was blocked by dependency checkout; iOS SDK and Xcode are unavailable in this Linux environment. TestFlight and on-device appearance are not verified.
