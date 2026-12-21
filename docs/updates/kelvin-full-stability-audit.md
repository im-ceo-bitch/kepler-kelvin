# Kelvin Passwords — cross-tab stability audit

Cumulative update on top of Conversation First and Vault Entry Stability.

## Source findings and fixes

| Area | Finding | Change |
|---|---|---|
| Chat / Vault / ID navigation | Hidden tab could keep requesting documents; heavy ID tree could be created alongside the other tabs | Mount ID on its first stable selection; bind chat loading and composer to active root, use one browse-key task and cancel obsolete presentation work. Keep existing Vault single-flight guard and typed navigation. |
| Chat file saving | Detached preparation could outlive the owning chat; stale completion could change a newer save's state | Generation-scoped cancellation and checks before commit and UI publication. |
| Vault file grids | Offset identities can be reused as filtered rows move | Group immutable file pairs by stable first-document ID. |
| Vault/OCR/file preview | Photo picker previously materialized arbitrary Data before checking size; compressed media could expand to huge decoded image surfaces; explicit image previews repeatedly decoded full images | Temporary-file import, preallocation size checks, 25,000,000-byte protected screenshot budget; bound image dimensions (120MP input, max 4096 px presentation/OCR, 480 px composer thumbnail), preserve original encrypted bytes and full-size export. As before, automatic Vault thumbnails use their smaller 8 MiB source budget. |
| File preview/export | Large file copy on main actor; stale output could appear after dismissal | Bounded off-main copy, cancellation and generation checks; remove view-owned temporary copies on exit. |
| Google / Apple Kelvin ID | A browser start failure and callback could each resume the same continuation; previous controller callback could affect current attempt | Single-attempt ownership, take-and-clear before resume, real active anchor, timeout and cancellation, stale delegate rejection. |
| iCloud/identity/mail HTTP | Entire response was downloaded before byte-limit validation | Enforce existing 32 MiB identity/cloud and 256,000-byte mail limits while receiving streams and cancel oversized streams. |
| Forma avatar/gallery | Frozen gallery tiles still mounted live WebViews; terminated content process could restart repeatedly | Frozen/inactive tiles use static assets, only active hero gets live renderer, one restart maximum. |
| Composer and camera | Photo/file tasks and permission callback could cross a context switch; camera capture could fire without an enabled active connection or accept old callback | Owned import/camera generations, capped cancellable file reads (existing 50 MiB per-file limit and configurable total), capture settings identity, actual connection guard, stale callback rejection. |
| Audio / geometry / Spyder ID | Recorder callbacks might mutate a later recording; numeric conversion on extreme model count; recovery-word bindings could outlive their arrays | Main-queue current-recorder check, finite geometry and safe count conversion, bounds-checked bindings and phrase verification. |
| Memory pressure | Markdown cache survived memory warning | Clear existing derived cache under memory warning. |
| App icon | Old light/dark/tinted/alternate assets | Replace the 4 RGB 1024 px assets with the exact supplied black Kelvin Passwords artwork, resized without recreation. iOS owns system tinting and mask. |

No persisted records, secret encryption keys, cloud keys, signing files,
application identifiers, backend configs or deployment workflow are changed.
An ordinary file's original bytes remain exportable; very large image previews
may be downsampled or unavailable rather than decoding unlimited pixels.

## Local verification (not native execution)

158 Python harness cases discovered: 141 passed, 4 skipped, 12 blocked by
missing swiftc, 1 blocked by missing clang. All eight new static regression
checks passed. The existing native Swift fixture tests and additional extreme
ComposerMotion cases still require the proper SDK. Full Xcode compilation is
not possible on this Linux runner. Local source ZIP is the recovered baseline
provided by the owner; live TestFlight revision is not independently verified.

The separate Mac diagnostic reported no matching local Vault crash report.
App Store Connect was not accessible in that diagnostic. No specific device
exception is established, so the original incident remains unconfirmed.

## Repeatable native test

On macOS with Xcode 26 and an installed iOS simulator, run:

    python3 KelvinTests/run_native_smoke.py --result /tmp/KelvinNavigationSmoke.xcresult

The harness creates a temporary copy of the Xcode project with an isolated
XCUITest target and a fresh simulator. It does not install on an existing
phone, touch real credentials, modify the production project, or deploy. It
uses ordinary device-only onboarding, repeated tab changes, all Vault category
buttons, a synthetic credential, ID root destinations, mail settings entry
and relaunch/background checks. The preparation-only path is verified locally;
the Xcode build and XCTest results have not been generated here. The native
test does not authenticate real ChatGPT, Apple, Google, Spyder, iCloud or mail
accounts; integrated provider tests and physical-device Face ID, camera, voice,
file import/export and large populated Vault regression remain release gates.
