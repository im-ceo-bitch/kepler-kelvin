# Kelvin Native Experience 003 — integration candidate

Base: the user-supplied cumulative UI Integration 002 overlay plus existing repository. No original 002 file paths removed. No changes to Kelvin engine sources, backend or GitHub workflows; the app Xcode target has one additional optional Cupertino glyph build phase and an alternate app icon build setting.

## Implemented
- Five system SwiftUI TabView tabs (Kelvin, Tasks, Vault, Services, You) connected to the existing chat and service panels. Original sidebar and destinations remain available. Tabs with service panels use the same AppState and existing guards; opening services while a chat is busy or contains an unsent draft is blocked to avoid overwriting chat/workspace state. Embedded panels have a back action for nested routes.
- Existing Kelvin drawer physics is reused in the upstream ChatGPTUI package: interactive directional UIKit pan, spring release, interruptible animation, rounded foreground surface, shadow, distinct sidebar surface, reduce-motion handling, selection haptics. Native glass groups in top toolbar and sidebar controls; current conversation highlighted. Original voice and chat routes retained.
- Streaming writes only on text changes, sampled every 100ms; scrolling throttled and suspended during user interaction, final scroll only when following the bottom.
- Primary app icon uses supplied white-background logo. Black variant is an explicit alternate via UIApplication.setAlternateIconName. White remains default in normal and dark system appearance; user-selected iOS tint may alter the system-rendered icon. Both transparent brand marks are cropped and normalized for light/dark theme. Signal Lime default; selected accent persists. Existing resources kept by path.
- Cupertino-first icon adapter used across many fixed-size custom icon sites (native menu/tab/system controls still use SF Symbols). The official Cupertino Icons 1.0.9 package is fetched during the app build phase, version metadata SHA-256 verified, and matching glyphs from Flutter 3.38.0 definitions rendered to template PNGs by a host-only CoreText tool. The font is not bundled or included in this ZIP. Generated files are placed in the app bundle before signing, with the upstream MIT notice and a manifest of coverage. On source/network/renderer failure the build logs an explicit warning and uses SF Symbols; no app runtime network dependency. This environment could not fetch the binary package, so actual glyph rendering and package coverage are not verified. Only parser and fallback were tested. The added step may increase cold build time; it reuses a cache on the same build host.

## Open-source-first provenance
The existing upstream ChatGPTUI and Kelvin's own drawer code are reused. The following external references were reviewed for native APIs and patterns; no entire sample apps are added as runtime dependencies and no direct third-party Swift source import is claimed:
- Apple Landmarks: https://developer.apple.com/documentation/SwiftUI/Landmarks-Building-an-app-with-Liquid-Glass — glass containers, native toolbars and tab composition.
- Michael Pchelnikov, Liquid-Glass-Examples (MIT): https://github.com/pchelnikov/Liquid-Glass-Examples — interactive gestures, native tab composition.
- GetStream awesome-liquid-glass: https://github.com/GetStream/awesome-liquid-glass — reference catalogue, not a runtime library.
- OpenAI SwiftUI Liquid Glass guide: https://github.com/openai/plugins/tree/main/plugins/build-ios-apps/skills/swiftui-liquid-glass — native glass implementation guidance.
- Flutter Cupertino Icons 1.0.9 (MIT): https://pub.dev/packages/cupertino_icons ; Flutter icon definitions at https://raw.githubusercontent.com/flutter/flutter/3.38.0/packages/flutter/lib/src/cupertino/icons.dart (BSD-style Flutter license: https://github.com/flutter/flutter/blob/3.38.0/LICENSE). Only icon name/codepoint data is read; no Flutter runtime or Dart code execution.

## Checks performed
- 129/129 existing portable Kelvin engine tests passed on Linux Swift 6.2.1.
- 12 drawer geometry assertions passed against ported source (Linux test harness).
- Swift syntax parse for iOS-target UI and App sources and host renderer passed; no iOS SDK type-check or archive performed.
- OpenStep Xcode project, Info.plist, and entitlements passed plutil lint.
- Icon definition parser, synthetic archive extraction/rejection, and no-network fallback tests passed. No actual CoreText rendering or asset catalog compilation was possible on Linux.
- Original UI file paths and prior overlay paths checked by SHA-256; original report retained, new map `003-upstream-file-map.json` includes updated SHA-256. Actual GitHub unpacker tested locally after packaging.

## Device acceptance (not yet performed)
On iPhone 11 and 13 mini: verify home icon switch in Settings/You, sidebar edge swipe and interruption, no interference with horizontal Markdown/table scroll or keyboard, dark/light logo contrast, each tab, secure Vault routes, chat history, stream while reading earlier messages, dictation, and existing Live controls. Confirm the build log contains `Kelvin: official Cupertino glyphs installed` rather than the fallback warning. Check the generated manifest in the archived app. Profile with Instruments; 60 FPS and parity with ChatGPT are targets, not verified claims.

