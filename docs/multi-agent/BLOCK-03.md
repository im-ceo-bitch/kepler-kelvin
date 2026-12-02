# Kelvin Multi-Agent · Block 03 — Grok Bots UI integration checkpoint

Накопительный пакет для `kepler-kelvin-main.zip` (commit cb58fda720344a2243eed0fb3793f35122c6d346). Включает все 13 оригинальных файлов Block 02 (в том числе Block 01). В исходной базе 609 файлов; изменены только `Kelvin/App/KelvinIntegrationBridge.swift` и `Kelvin/Interface/Sources/ChatGPTUI/ChatGPTView.swift`. Bundle ID, Xcode project, CI, backend, существующие runtime и OpenClaw не заменяются. Не устанавливает службы автоматически.

## Что подключено

- Native sidebar → Agents → isolated full-screen WKWebView. Основной Kelvin остаётся неизменным. Separate pairing in per-workspace device-only Keychain. Existing Mac/AI/Vault credentials never copied or forwarded to the page. The separate owner pairing points to one Mac team, not a separate team per Kelvin workspace. Do not reuse across workspaces without explicit intent.
- Complete original source snapshots of the three user-provided UI projects (127 files), SHA-256 manifest, MIT notices. `prepare.py` stages a disposable build tree, checks the original archive and individual file hashes, copies the original gbot-ui source, and inserts small host integration seams; originals remain untouched. Original `GrokBotMobileApp`, `MobileChatList`, `MobileChat`, `MobileComposer`, group dialog, context menu, transcript and style components provide the actual mobile UI. The new owner panel supplies real model selection and restricted administration rather than claiming the upstream demo settings work. Original OpenGrokBot is retained as a reference, not started or linked as a second engine. Original Grok Bot Characters JS is loaded and its lifecycle/state is connected via a small React adapter. Fonts/wallpapers of unverified provenance are retained in source snapshots only, not deployed. System fonts are used. Full original xAI code is not available; these are independent MIT recreations.
- `server.py` exposes a narrow allowlist of operations against the previously implemented Owner adapter: roster, models, creation with explicit model and Ask, direct messages, mentions-only groups, member changes, interrupt, role/instructions, skill toggles, memory read/hash-checked write, archive, avatar preferences and request denial. No raw upstream proxy or unrestricted API, no provider auth tokens on the phone. Unsupported actions show a message instead of simulating success. Provider authorization and allowing/answering sensitive requests remain in original owner interface/CLI on Mac.
- Real roster and most recent 50 history entries are refreshed at 3.5 s while visible. Text messages only. The upstream server executes work; closing the page does not stop it. This is polling, not token-level streaming; group replies are persisted by original upstream. Kelvin external manager is pinned when bound; use main Kelvin chat for Kelvin's own conversation. No duplicate Kelvin agent runs. The original Block 01 capability for delegation remains available; no new group speaking capability is invented.
- The UI still requires actual React dependency installation/build and Mac/iPhone acceptance. No real agent calls or OAuth in this environment. It is a source integration checkpoint, not a tested binary release.

## Deployment (on your Mac)

1. Apply part 01 first, wait for the existing unpack workflow to complete successfully and remove the ZIP, then apply part 02. Do not upload both ZIPs in one commit. The installer reconstructs the original upstream archive privately and checks its original SHA-256. Do not apply Block 01 or 02 separately on top. If you have already installed the Mac runtime, do not reinstall/overwrite it. Follow `BLOCK-01.md` and `BLOCK-02.md` for original service, owner pairing, model login and manager bind. `manage.py roster` and `models` must succeed on Mac. Leave OpenClaw running.
2. Build the actual original UI with Node 24 and pnpm 10.12.4 (the gbot-ui lockfile's declared version); keep the separate OpenMausBot pnpm 10.33.0 as specified in Block 01. Do not alter the upstream lockfile or install globally as root.

```sh
A="Kelvin/MacRuntime/MultiAgent/AgentsUI"
BUILD="$HOME/Library/Application Support/Kelvin/AgentsUI-build-03"
python3 "$A/prepare.py" "$BUILD" --pnpm /absolute/path/to/pnpm
```

A new build directory is required (no overwrite). The script performs a frozen-lockfile installation, Vite production build, full TypeScript check, and copies MIT notices. If either check fails, stop; do not use the incomplete build. The build can use npm registry access; do not run it from an untrusted network/source. The server serves only the generated `app/dist` and no source files. No auto-installation from a model.

3. Provide a dedicated **private HTTPS** origin for this service on your existing trusted private networking setup (e.g. a private authenticated tailnet HTTPS reverse proxy). Route only this dedicated hostname's root to `127.0.0.1:8789`. Do not publicly expose it or reuse a general website origin. The Python service deliberately does not bind a public interface. It relies on your trusted private TLS terminator, which must preserve Origin, Authorization and Cookie, never cache authenticated responses or log authorization. Do not change the existing OpenClaw tunnel or Cloudflare deployment. Use the exact HTTPS origin with no path. A separate server pairing confers owner-level team operations; only pair your own trusted device. Browser/page code is trusted source; no isolation from same-UID processes on Mac.

```sh
python3 "$A/server.py" pair https://YOUR-PRIVATE-AGENTS-HOST
python3 "$A/server.py" serve --dist "$BUILD/app/dist" --port 8789
```

Enter the printed one-time-generated pairing secret directly in the iPhone app (never send in chat or logs). It is a reusable pairing credential until locally rotated/revoked. The page receives an expiring Secure/HttpOnly/SameSite cookie only. API POST requires matching configured Origin. Pairing rotation invalidates prior cookies. For immediate revocation stop the server and run `python3 "$A/server.py" revoke`; this does not revoke existing OpenMausBot model sessions or stop tasks. Service runs foreground: use your existing trusted supervisor after acceptance if 24/7 is needed. No launchd changes were made.

4. Build TestFlight from the unchanged project configuration. Open Kelvin sidebar → Agents → enter origin and pairing. After connection, test only a harmless specialist with a model you have actually authorized. The browser page is hosted on Mac; no large Node dependencies in the iOS binary. Forget pairing clears local Keychain only; revoke on Mac to invalidate remote access.

## Acceptance checklist

- Open and close Agents without losing a Kelvin draft or changing main chat state. Check portrait, landscape, dark appearance and dynamic keyboard, iPhone 11/13 mini.
- Start with the bound Chief of Staff; ensure no second manager is created. Create one specialist with a real model and Ask; confirm it appears in original OpenMausBot and in iPhone after refresh. Change model and verify exact provider and model in original owner API. Confirm no fallback when unavailable.
- Send harmless text, inspect saved history, verify stop against an actual running task. Create a group with 1–4 specialists and mention a member. Compare saved messages. Check skill and memory read/write on test agent, avatar persistence, archive. No approval of sensitive commands from this UI.
- Confirm denied requests, expired credentials, pairing rotation, invalid URL, Mac offline, and no unsafe automatic retry. Check RAM/CPU on Intel Mac while Spyder and OpenClaw run. No resource benchmark was performed here.

## Explicitly not complete / next acceptance work

No full Vite/tsc dependency-backed build, Xcode type-check/sign/build, browser rendering, TLS/WKWebView cookie end-to-end, or live provider tests were possible in the Linux environment with no npm DNS/network. No claim of pixel-perfect design. Real-time token/event streaming, full timeline/tool cards and pagination, raw attachments, voice/ASR/live mode, computer control, owner approval/answer in-app, direct provider OAuth in-app, and Kelvin's own authorship in group rooms are not connected. The original settings component and desktop shell are included as source but the mobile owner settings are provided by a narrow integration panel; not all original settings controls are wired. Upstream demo features are not treated as live. The UI uses original components but it has not been visually tested. This package does not replace the user’s Mac or iPhone acceptance. Do not activate production-sensitive skills before acceptance.
