# Kelvin 4.1 — Forma integration (source bundle pending)

This overlay applies to `kepler-kelvin-main 18.zip`. It contains the SwiftUI host and a build-time adapter to the existing `lenML/gbot-ui` GrokBotAvatarMark component, not a substitute animation engine. That project is a third-party MIT-licensed recreation, not xAI source. Its `circle` alias selects its `blob` shape. The original Kelvin historical avatar repository was not independently identified.

## Installation

1. Apply the overlay using the existing Unpack Kelvin update workflow. The standard ZIP unpacker does not accept `.github` paths. The included `docs/forma-prepare-workflow.yml` is a separate optional workflow template; copy it to `.github/workflows/prepare-forma.yml` to prepare the actual asset on GitHub, or use the local command below.
2. Review an exact commit of https://github.com/lenML/gbot-ui. On GitHub, run `Prepare Kelvin Forma asset` with that commit SHA, download the workflow artifact, extract the inner `kelvin-update-forma-assets.zip`, review its contents, and upload that inner ZIP to the repository root for the existing unpacker. Alternatively on a development machine with Node 22 and Corepack/pnpm: `python3 Kelvin/Forma/Build/prepare.py --revision <40-character reviewed commit>`; or use `--source /path/to/clean/gbot-ui`. The script builds only the avatar and its own adapter, records provenance, copies notices, and produces local HTML with no external runtime loads. Do not perform this dependency preparation inside a signing job.
3. Run existing TestFlight (Intel or Apple Silicon), after confirming that `forma.html`, `provenance.json` and `THIRD-PARTY-NOTICES.txt` are present and reviewed. The application falls back to the original native indicator when the bundle is absent or invalid. This initial patch does not include the generated original avatar asset because the upstream download was blocked in the preparation environment.

## Behavior and limits

- Home: round avatar, idle animation; touch temporarily selects the existing listening animation. Original library handles pointer gaze on supported fine-pointer devices, not iPhone finger tracking.
- Chat: thinking while actual request is pending, done for a short time after actual completion, alert for failure. Latest assistant response has a live avatar; historical rows do not allocate WebKit renderers. On background or hidden tab, animation is paused. Reduced motion respected. Existing chat response, stop, retry, rich responses, storage and secure flows unchanged.
- The current transport returns a completed response, not incremental UI tokens. No simulated streaming or semantic/voice analysis is added. Existing optional message tone maps to available visual states; most current messages have no tone. Original library exposes seven states, not a separate sleep/joy/sadness state for every emotion. No voice features are enabled.
- No prompts, response text, credentials, passwords, files or vault data are passed to the renderer. It receives only state, size, colors, and boolean UI settings. No network or persistent website data. No new backend, native SDK, signing settings, or package dependencies.

## Validation boundaries

Swift syntax parsing and portable contract tests are not a substitute for an Xcode build. The upstream Vite build and the WKWebView rendering on an actual iPhone must be verified after preparation. Confirm start/stop/cancel, success/error, new chat, older chat, tab switching, background/foreground, dark/light, accent, Reduce Motion and scrolling on a real device.
