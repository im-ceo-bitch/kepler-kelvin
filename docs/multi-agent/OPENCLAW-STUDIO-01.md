# Kelvin Agent Studio — OpenClaw connection (first integration checkpoint)

> **Unified 0.4:** manual installation and preflight commands below are historical. Use [KELVIN-UNIFIED.md](KELVIN-UNIFIED.md) for the current one-bundle build and app-managed setup. Do not migrate or reauthenticate OpenClaw to connect the unified app.

## Scope

This additive update uses the existing Grok Bots-inspired WKWebView screen and the existing private HTTPS owner pairing. It adds an opt-in `openclaw` backend to `AgentsUI/server.py`; the original `openmaus` backend stays the default and unchanged in behavior. It does not install OpenMausBot, launch a new model runtime, change OAuth, bind Telegram, migrate memory, change the iOS Bundle ID, modify CI or replace other UI. It is a source checkpoint for chat-only agents, NOT the full engineering workflow or a macOS build.

The adapter calls only the installed OpenClaw CLI's Gateway RPCs, not local inference fallbacks. It requires current keyed `agents.entries` with explicit ownership (`agents.ownership: explicit`), working config CAS, one unambiguous existing owner with exactly one OpenAI OAuth profile, and matching OAuth access for each specialist. Older/list/implicit agent installations fail closed: do not auto-migrate, reset, upgrade, restart or copy credentials. The exact installed version and response schemas must be checked on the actual Mac. A model in the catalog is not proof of live inference availability. The existing subscription connector can internally use OpenAI's Codex OAuth/harness; filtering model IDs does not prove access to the consumer ChatGPT web chat runtime. No separate Codex executable is invoked by this adapter. Do not use unsupported credentials or attempt to bypass provider access restrictions.

New agents have unique private workspaces and explicit GPT model, no configured fallback, exact model policy, empty skills and deny-all tools with elevation disabled. They are not assigned to any channel. The original owner and channel configuration are never included in the write patch. Config writes use the Gateway revision hash, verify unrelated agent entries and routing after the write, and do not auto-retry. A supported config change can trigger a Gateway-controlled reload: run initial acceptance only when current tasks are idle and take a backup first. Never treat a post-write check as an automatic rollback. Pending registrations are kept for manual reconciliation, not recreated. Existing OAuth is neither exported nor copied. The local CLI process runs as the logged-in Mac owner; this is a trusted-owner interface, not multi-user tenancy or a hard OS sandbox. No terminal, filesystem, screen, simulator, delegated tools or arbitrary RPC exposed to mobile agents in this checkpoint. Underlying host policy and provider runtime must be validated before permitting tools in a future block.

Agent appearance, name, title, instructions, selected model and pending operation state are stored privately on the Mac. `SOUL.md` is written only in the specialist workspace. Chat history is read from a dedicated Gateway session; `chat.send` uses a persistent request ID and `chat.abort` targets that session and run. Polling, not token streaming. Changes to instructions/name/model start a new dedicated session; old Gateway history is retained but not navigable from this version of Studio. Archive hides the specialist from Studio, never deletes the agent or data. No handoff groups, memory editor, pause/resume, image attachments or vision tools are implemented in OpenClaw mode. If a submission or config operation times out, do not resend blindly. Inspect Gateway state locally.

## Mac deployment — run from repository root after update unpack succeeds

1. Confirm the existing Telegram bot is responsive and no important tasks are running. Use your own established secure backup procedure for the OpenClaw state (backup includes sensitive auth; keep it local, never upload it). Do not change the currently working Gateway or auth. Run commands in the same Terminal user/profile that runs your working OpenClaw:

```sh
openclaw --version
openclaw gateway status
A="Kelvin/MacRuntime/MultiAgent/AgentsUI"
STUDIO="$HOME/Library/Application Support/Kelvin/OpenClawStudio"
python3 "$A/openclaw_adapter.py" --home "$STUDIO" preflight
```

Preflight only reads Gateway health/config/model catalog and OAuth metadata. It creates the private Kelvin Studio directory and lock if missing, but does not modify OpenClaw. If it reports explicit ownership, OAuth, catalog or incompatible contract errors, STOP and inspect on Mac. Do not run `doctor --fix` or `agents add` automatically. Do not send raw config/token/auth output to support. The existing model-provider selection must be inspected locally before live acceptance. This checkpoint intentionally does not migrate a single-agent or legacy installation to explicit ownership.

2. Build the existing original Grok Bots UI from the checked source snapshot. Requires the upstream-declared pnpm 10.12.4 and compatible Node installation; do not install packages as root. Use a fresh build directory and wait for the frozen lockfile build AND full TS type-check to succeed:

```sh
BUILD="$HOME/Library/Application Support/Kelvin/AgentsUI-openclaw-01"
python3 "$A/prepare.py" "$BUILD" --pnpm "$(command -v pnpm)"
```

3. Use a **separate** trusted private HTTPS origin and port (e.g. existing private tailnet HTTPS termination), routing only to `127.0.0.1:8791`. Do not use a publicly accessible hostname/tunnel; do not change existing Telegram/Gateway tunnels. Your reverse proxy must preserve Origin, Authorization and Cookie; must not cache or log credentials. Replace the placeholder with your real private HTTPS origin. Keep its existing TLS verification active. The existing iOS host requires HTTPS and will reject HTTP/self-signed invalid certificates.

```sh
python3 "$A/server.py" --home "$STUDIO" pair https://YOUR-PRIVATE-AGENTS-HOST
python3 "$A/server.py" --home "$STUDIO" serve --backend openclaw --dist "$BUILD/app/dist" --port 8791
```

This is an opt-in foreground service. Do not start it under sudo. The printed dedicated pairing secret is reusable until rotated/revoked; enter it directly in Kelvin, never post it in chat. It is NOT a provider token. The existing iOS Agents view has separate device-only Keychain storage; if paired to the original service, use its menu to forget/reconnect to the new origin. There is no need for a new iOS binary solely for this server-side UI change if the installed app already contains the existing Agents host. Otherwise use your existing unchanged TestFlight pipeline. A new macOS app/installer is not included.

4. In Agents, tap + Agent. Create `Design Engineer` with simple harmless prompt (e.g. "Describe your role; no actions"), choose an actual available ChatGPT model, shape and color. Verify it appears, send one short text, verify live response and that existing Telegram still replies. Test model change, profile edit, reopen and confirm persisted appearance, Stop on a real run, disconnect/reconnect. Create Swift Engineer only after first agent passes. Computer permission is intentionally disabled.

## Recovery / rollback

Stop only the Studio server (Ctrl-C in its own Terminal). To invalidate the mobile pairing:

```sh
python3 "$A/server.py" --home "$STUDIO" revoke
```

No OpenClaw service or Telegram stop is needed. This does not cancel accepted model runs or delete registered specialists. For pending registrations, inspect local state first:

```sh
python3 "$A/openclaw_adapter.py" --home "$STUDIO" pending
python3 "$A/openclaw_adapter.py" --home "$STUDIO" reconcile kelvin-studio-REPLACE_WITH_ACTUAL_ID
```

Reconcile verifies the actual registered agent policy, OAuth and instructions and only then marks it ready. If the Gateway did not commit the patch or another mutation changed it, reconciliation refuses; a manual owner decision is required. Never reset original state, run an automatic rollback or remove unknown agents. Original OpenMaus UI mode remains available separately with its original home and port. To roll back source, revert only the files in this ZIP; do not restore a stale full repo over other changes.

## Verified in Linux sandbox

- 16 new adapter unit tests with a mocked Gateway (creation, config conflicts, no fallback, OAuth matching, exact session, pending run, stop, profile/model edit, archive, history filtering).
- 21 original UI facade/HTTP security tests and 67 original team/owner tests (104 total).
- Original UI snapshot staging and integrity checks; TSX transpilation syntax (0 diagnostics).
- No actual OpenClaw Gateway, OAuth, model call, dependency-backed Vite/TypeScript build, macOS/Xcode or iPhone test performed. The server needs live acceptance; no claim of a production-ready release.

References: https://docs.openclaw.ai/gateway/configuration/config-rpc ; https://docs.openclaw.ai/gateway/config-agents/entries-and-multi-agent ; https://docs.openclaw.ai/concepts/multi-agent ; https://docs.openclaw.ai/gateway/protocol/rpc-session-control ; https://docs.openclaw.ai/cli/models
