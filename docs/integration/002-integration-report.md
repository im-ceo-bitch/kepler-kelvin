# Kelvin UI integration 002 — cumulative source update

Supersedes integration 001. The independent MIT-licensed ChatGPT iOS UI package is the active UI; the existing Kelvin app target hosts it for release identity and engine access. This is not official OpenAI source code.

## Preservation

Original UI ZIP: 258 regular files + 43 directory entries. All 258 regular files are represented in this update, 247 byte-identical and 11 adapted for host integration. See `upstream-file-map.json` for original paths, destination paths and both SHA-256 hashes. Seventeen hidden upstream metadata files are retained under `Kelvin/Interface/UpstreamMetadata` because the existing update workflow prohibits hidden paths. Directory entries are implicit in the ZIP. No upstream page or file is removed. Existing Kelvin source and test files are retained; backend configuration and GitHub workflows are not overwritten.

## Connected to existing Kelvin functions

- Main chat: real sessions, streaming, stop, branch/edit/retry, rename/pin/archive/delete, sharing, model selection, native speech input/output.
- Projects: existing Kelvin workspaces and workspace isolation.
- Work: local and remote task history/details, cancellation and existing task-management tools; Codex requests use the existing authorized OpenClaw route.
- Memory: real stored records and protected management; Vault intents use the existing protected flow.
- Settings and contextual management: existing providers, account/security, connections, devices, local runtime, learning, Vault, activity, memory, workspaces and other existing service controls. Some individual Kelvin management views remain embedded as contextual sheets; the old root shell is not the active navigation UI.
- Original voice presentation retained. Existing local voice and N.E.K.O. Mac relay can be connected; explicit authorization for audio, camera/photo sharing, approved memory and remote tasks; native expressive voice integration where configured. Camera/photo data is scoped to the authorized session. File import supports local extraction from PDF and text formats for review before send.

## Deliberate limits

No iOS screen-sharing transport, general raw image/file transport in the text engine, camera flip/flash transport, or native third-party ChatGPT service backends are added. Original corresponding pages remain as previews; plugin catalog, Sites, Images, Dot, Health, Finance, Scheduled and other unsupported provider features do not imply real service availability. A paired/running relay or other configured existing service is necessary where applicable. Some upstream labels/fixtures remain in preview pages.

Minimum OS follows the upstream UI: iOS 26+, upstream toolchain Xcode 26.4+. Existing bundle identifier, signing team, entitlements and Keychain code remain. The old source UI is retained for preservation; only its individual functional management controls are used when needed. This is a source integration candidate, not a device-verified release.

## Validation

- Existing portable Kelvin engine tests: 129 passed, zero failures.
- Swift frontend syntax parse for integration and upstream sources targeting arm64 Apple iOS 26: passed; not an SDK type check.
- Upstream manifest verification: 258/258 files present, zero missing.
- No Xcode/iOS SDK/device in this environment. No iOS build, signing, TestFlight or end-to-end remote/live validation claimed. UI dependency resolution and UI test suite are not confirmed.

Apply only this cumulative ZIP to the existing Kelvin repository, with no other pending `kelvin-update-*.zip` files. The existing unpack workflow applies the overlay and leaves existing backend and CI unchanged. Verify iOS build and test real services before distribution.
