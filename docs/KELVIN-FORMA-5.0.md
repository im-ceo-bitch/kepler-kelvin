# Kelvin Forma 5.0 — Bloub / persistent chat header

The user-provided Bloub source files are preserved byte-for-byte (excluding three hidden development metadata files rejected by the unpack workflow) at `Kelvin/Forma/Upstream/Bloub` (ZIP comment revision `b4bb3c1b5f93c7b87a2e8d620f667c4093d97749`; not independently verified against remote). MIT license included. This is a third-party recreation, not official xAI source. The new renderer does not use the previous gbot-ui files; the additive unpack workflow cannot delete them. See FORMA-5.0-DELETE-MANUALLY.txt.

The offline host uses the upstream framework-free `BotEngine`, its measured geometry, eyes, shapes, expressions, effects, timing and gaze calculation. The adapter mirrors the SVG layer order of upstream `BloubBot.vue`. There is no React, Vue runtime, CDN or remote networking in the chat renderer. The SwiftUI header is outside the scrolling transcript, with a single persistent renderer; tap Kelvin to open native character settings. All 14 upstream animation states can be previewed, with 8 shapes, 12 colors and 16 resting expressions. Actual chat states map to upstream animations. Local settings use AppStorage. Reduced motion and inactive views stop the frame loop.

This is a visual-fidelity-first integration: the SVG renderer still runs in a restricted local WKWebView. It is not a Swift/CoreGraphics port. The full original timeline editor and SVG/PNG/GIF/MP4 export source are preserved but not exposed through Kelvin's native UI in this update. The selected color is independent of the general interface accent, with light/dark adaptive default ink.

## Rebuild locally

With Python 3, Node and TypeScript `tsc` installed, run `python3 Kelvin/Forma/Build/prepare.py`. No npm install or network is needed for this renderer. The generated HTML, license and file hashes are checked in.

## Validation

`python3 -m unittest discover -s KelvinTests -p test_forma_bundle.py` verifies CSP, paths and source hashes. `python3 KelvinTests/forma_browser_smoke.py` requires Playwright and Chromium and tests all 14 states and customizer values, pause, reduced motion, touch and no network requests. The modified Swift files were parsed using Linux Swift; Xcode build, iPhone layout, frame rate and WebKit runtime must still be validated on device. This is an additive unpack-workflow overlay. Delete the explicitly listed obsolete files separately if desired. No runtime engine or animation files were changed relative to the full Forma 5.0 snapshot.
