# Kelvin Agent Studio — Block 03: macOS desktop presence

> **Unified 0.4:** manual installation and preflight commands below are historical. Use [KELVIN-UNIFIED.md](KELVIN-UNIFIED.md) for the current one-bundle build and app-managed setup. Do not migrate or reauthenticate OpenClaw to connect the unified app.

Cumulative source update: Blocks 01, 02 and 03. This is a separate macOS 14+ SwiftUI/AppKit **Agent Studio client**, built from the same repository, not a port of every iOS page. It preserves the existing iOS `com.kelvin.ac` target, existing Kelvin local console, OpenClaw runtime, ChatGPT authorization, Telegram, backend and CI. The Mac bundle uses `com.kelvin.ac.desktop`. The chat/profile/agent designer surface reuses the actual checked Grok Bots React components in a private WKWebView, now opting into the original desktop two-pane layout using a user-agent marker. It is not a fully SwiftUI reimplementation of that frontend. No upstream demo computer screen is enabled. Engineering, connection state, status menu and floating panels are native. Floating Forma are round SwiftUI approximations using the stored color, not the upstream SDF engine or a claim of exact avatar parity; nonround profile shapes remain in the Grok Bots view. Other iOS features (Vault, live voice, browser, etc.) are not ported in this checkpoint.

## Safety and compatibility before starting

- Read `OPENCLAW-STUDIO-01.md` and `OPENCLAW-STUDIO-02.md` first. The current OpenClaw installation must pass real read-only preflight; its exact model and OAuth contract must be validated locally. No automatic migrations, provider changes or OpenClaw upgrades. Claude is not required or enabled. The connector may internally use its existing OAuth harness; no separate Codex executable is installed or invoked by this client. Consumer subscription access and quota are not guaranteed.
- Build for the actual Mac: `sw_vers`, `uname -m`, `xcodebuild -version`, `xcrun swift --version`, `xcrun simctl list devices available`. The Mac GUI targets macOS 14.0+, uses no macOS 26-only Liquid Glass API and supports an Intel build. Building the existing **iOS 26** target still needs a compatible Xcode and simulator SDK/runtime, separately. Apple lists Xcode 26 as requiring macOS Sequoia 15.6+; consult its current Xcode matrix for the exact installed release. A MacBook Pro 2018 is officially supported by Sequoia, not Tahoe; do not automatically upgrade or patch the OS, Xcode or iOS target to make this work.
- Never expose the service or Gateway publicly. Use the existing trusted private HTTPS origin from Block 01; standard TLS validation remains enabled, no self-signed/trust bypass. Use the canonical HTTPS origin without a path or explicit default port. The existing pairing secret is an owner-level reusable credential, shared by the two clients, not per-device authentication. Rotate/revoke in the server if compromised; rotation invalidates both devices. Keychain stores only this separate Studio credential. The new native API accepts the same bearer secret + matching Origin, only when the server uses `--backend openclaw`. It allows snapshot, job details, Start/Pause/Stop, not chat, raw RPC, shell, approval, Resume or file access. Chat/profile changes continue using the existing authenticated web facade. No public CORS. Native requests do not follow redirects; no custom server-trust override. Native and web clients do not persist HTTP cookies/disk cache.
- The GUI is an interface, not an executor; do not grant it macOS Screen Recording or Accessibility just to show floating agents. The previous worker performs authorized simulator-only capture/commands and transmits the approved test screenshots/source to the existing provider. No system-wide continuous screen capture, mouse hijacking, or unrestricted developer shell. One job, one simulator, bounded iterations, limited animation and polling. Keep the Mac awake and logged in. Internet is needed for ChatGPT. Use a dedicated simulator with no personal data or production credentials. The worktree is not an OS sandbox.

## Apply the cumulative update

Upload only `kelvin-update-agent-studio-03.zip` to the repository root; wait for the existing `unpack-kelvin` workflow to apply it. It contains the earlier two updates with the current cumulative files, plus `Kelvin/MacRuntime/Desktop`. It deliberately does not overwrite `.github/workflows`, iOS project/signing, original upstream bundles or backend configuration. If other updates changed these same paths after the supplied snapshot, compare first rather than blindly overwrite. Pull the resulting committed repository on Mac using your normal Git workflow. Do not overwrite uncommitted local work.

## Prepare the existing private service

From the root of the repository, run the original preflight as the same ordinary Mac user:

```sh
A="Kelvin/MacRuntime/MultiAgent/AgentsUI"
STUDIO="$HOME/Library/Application Support/Kelvin/OpenClawStudio"
python3 "$A/openclaw_adapter.py" --home "$STUDIO" preflight
```

If it fails, STOP before any agent creation; do not run automatic repairs. Confirm Telegram responds and check existing tasks. The updated web assets must be built with the frozen upstream dependencies in a fresh directory. On the Mac, ensure the upstream-declared pnpm 10.12.4 is available.

```sh
BUILD="$HOME/Library/Application Support/Kelvin/AgentsUI-openclaw-03"
python3 "$A/prepare.py" "$BUILD" --pnpm "$(command -v pnpm)"
```

If an older Studio server is running, stop **only that Studio server** after its current owner operations complete. Leave OpenClaw, Telegram and the worker alone. Reuse the previously paired private origin and its existing secret; do not call `pair` again unless setting up for the first time or intentionally rotating the code. For a new setup, use the `pair` procedure in Block 01 and enter the printed code directly in each client. Start the updated facade using the port already mapped by your private HTTPS route:

```sh
python3 "$A/server.py" --home "$STUDIO" serve --backend openclaw --dist "$BUILD/app/dist" --port 8791
```

Keep this service running in its Terminal or your existing trusted local supervisor. No new external tunnel is created by these scripts. The Mac GUI and iPhone use the same service, not two databases. An older service without `/api/desktop` will fail desktop connection clearly rather than silently switching backend.

## Build the Mac client

From repository root on the Mac, no sudo:

```sh
bash Kelvin/MacRuntime/Desktop/build-macos.sh x86_64
```

The script creates a fresh private build directory under `~/Library/Application Support/Kelvin/DesktopBuilds/`, builds only the independent Swift package using at most two Swift build jobs, bundles the existing Kelvin icon, sets the Mac bundle ID, ad-hoc signs the app and verifies its signature and architecture. No dependencies are downloaded by the Swift package. The output path is printed. Open that `Kelvin.app` in Finder. This is a local development build, not Developer ID signed/notarized software. An ad-hoc rebuild may prompt for Keychain access again. Do not disable Gatekeeper globally. On a compatible Apple Silicon machine you can use `arm64` or `universal` (both slices need compatible SDK/toolchain). To also make a local DMG:

```sh
KELVIN_CREATE_DMG=1 bash Kelvin/MacRuntime/Desktop/build-macos.sh x86_64
```

The separate package does not alter Xcode project settings. A future distribution pipeline can sign/notarize the resulting bundle once Apple credentials and a target runner are explicitly configured. This update does not modify the existing ZIP unpacker's protected CI directory.

## Use the app and verify

1. Open Kelvin.app → Connections. Paste the private origin and the dedicated 64-character Agents pairing code. Connection is accepted only after the real native Studio snapshot responds. Check the same specialists appear on iPhone and Mac. The original Kelvin in Telegram remains separate and unchanged. A snapshot is proof of the Studio service, not proof that ChatGPT, Xcode or the worker is healthy. Test real agent replies on the two specialists as in Block 01.
2. Agents uses the same host-owned agent store and real chat/profile actions. Create and edit an agent on Mac or iPhone; verify it appears on the other. The desktop app uses the original desktop Grok Bots surface with disabled/unconnected demo computer preview. Chats are polled, not token streaming. Group/voice/computer features not supported by the adapter are not suddenly functional on Mac.
3. Enable floating agents via the toolbar or menu bar. At most four ready agents appear (busy agents first); color comes from their persisted appearance. Move windows by their backgrounds. Click the round Forma to expand the small panel and Hide. Reveal hidden agents through the menu. Working animations are rate limited to 20 fps, respect Reduce Motion and stop when idle, disconnected or a stop/pause is requested. Status derives from the real registry/job state and refreshes approximately every 12 seconds plus request latency. Stale/offline state is labeled. It does not indicate emotions inferred by the model or capture a desktop. Closing the main window leaves the menu bar and floating panels; quitting the interface closes them but does not stop a worker or already accepted requests.
4. Create the first engineering job locally using the exact command in Block 02 (`engineering.py create` with explicit trusted repo, dedicated UDID, two specialist IDs, goal, allowlisted Swift files, bounded iterations and test-build/model-data authorization). The Mac app's native Engineering page shows jobs, watch-lock status, reports, Start/Pause/Stop. Start is available only with a detected `watch` worker, ready state and no conflicting pending markers. Pause/Stop requests are cooperative; a receipt is not completion. Local preparation, inspecting the exact diff, approving its SHA256, Resume and interrupted-run reconciliation still use the original local CLI; these actions are intentionally not exposed through the new HTTP API. No auto-approval or auto-merge. A running job may outlive the GUI. Reports may be refreshed from the native page.
5. Check actual simulator baseline, candidate, before/after reports, and preservation of Telegram. Confirm no unintended changes to OpenClaw ownership/auth, original checkout, other sessions or iOS target. If anything fails, stop the Studio workflow and inspect private artifacts; don't repeat ambiguous model submissions.

## Optional background worker (current logged-in macOS session)

The supported simple path is `python3 "$A/engineering.py" --home "$STUDIO" watch` in its own Terminal. It is independent of both GUIs. Block 03 also provides an opt-in launchd registration for that exact watch worker; it does not install a permanent login item, start the facade, create a job or restart OpenClaw. Run only if there is no existing watcher and all queued/running/unresolved jobs are reconciled. It uses the current absolute PATH, a minimal environment and read-only preflight. Custom `OPENCLAW_*` environment overrides are rejected: in that case use the original Terminal. No credentials are copied. The label is `com.kelvin.ac.studio-worker`; log/plist files are private under `$STUDIO/desktop-worker`. No automatic restart on worker exit.

```sh
python3 Kelvin/MacRuntime/Desktop/start-worker.py --home "$STUDIO" start --authorize-background-worker
python3 Kelvin/MacRuntime/Desktop/start-worker.py --home "$STUDIO" status
```

The watch lock indicates that a watcher holds the lock, not that it is healthy or completing jobs. Do not run the Terminal watcher and launchd watcher simultaneously. To unload the optional worker, first stop/finish all jobs, verify no Xcode/Simulator/model run is unresolved, and stop accepting new jobs in the facade. Then `launchctl bootout "gui/$(id -u)/com.kelvin.ac.studio-worker"`. Keep the private artifacts. Before a new launch registration inspect the retained plist and remove only that known file if intended; no automatic replacement. The app never kills processes or boots out services. This launchd setup is not tested on a real Mac here.

## Verification performed in Linux

- Python regression suite: 141 passing tests (131 from Blocks 01/02 and 10 new desktop HTTP/watch-lock tests).
- Swift DesktopCore: 7 passing XCTest tests (HTTPS validation, pairing roundtrip, wire contract, status, control gates, snapshot decode). Mac-only SwiftUI/AppKit/WebKit sources pass Swift parser syntax check; no Apple SDK typecheck or macOS binary produced here.
- Upstream snapshot staging/checksums passed; updated App.tsx transpile syntax passed. No pnpm dependency-backed build, full TypeScript typecheck or actual UI preview in this environment.
- Shell syntax, Python syntax and Info.plist format checked. No live OpenClaw/ChatGPT, real Mac app build, launchd registration, Xcode, Simulator, TestFlight, code signing or notarization verified. Treat this as a source checkpoint, not a ready-to-install binary.

Apple compatibility references: https://developer.apple.com/xcode/system-requirements/ ; https://support.apple.com/en-us/120282 ; https://support.apple.com/en-us/122867 ; https://developer.apple.com/documentation/webkit/wkwebview ; https://developer.apple.com/documentation/swiftui/nsviewrepresentable .
