# Kelvin Local Autonomy — cumulative integration checkpoint

## Scope and evidence

This is a source overlay, not a signed installer or a TestFlight release. It supersedes the earlier 16-file autonomy overlay. Python unit and loopback integration suite: 49 passing on Linux. Swift compiler parsed changed Swift sources, and type-checked the Foundation-only Mac bridge on Linux; AppKit, SwiftUI, Apple Security, iOS SDK and native permission flows cannot be validated there. Live model/Telegram/Tailscale credentials have not been used. No public listener, no new Cloudflare route, no OpenClaw changes. The existing iOS adaptive ModelRouter is preserved.

### 1. Local-first intelligence

Run installation from README.md. Use a private Python environment and an explicitly selected local model server (OpenAI-compatible llama.cpp or equivalent) listening only on `127.0.0.1:8080`; no model downloads or server are bundled. The Intel 8 GB Mac should use a small quantized model; performance not measured. Known commands bypass inference entirely. A new command may result in text or a validated proposed plan of 1–8 existing allowlisted steps; confirm before execution. No arbitrary generated shell/GUI code. Models cannot execute directly. External requests include only the current explicit prompt, not stored history, Telegram messages or workspace memory. Do not include secrets. Model service credentials are separate Keychain items; enter them through Keychain Access (account `kelvin-local-runtime`, services `Kelvin Runtime Model openai`, `Kelvin Runtime Model anthropic`, `Kelvin Runtime Model gemini`). Configure actual account-supported model IDs, not example placeholders.

```sh
R="$HOME/Library/Application Support/Kelvin/MacRuntime/kelvin_runtime.py"
python3 "$R" model-config --mode private local=YOUR_LOCAL_MODEL --confirm
python3 "$R" model-status
python3 "$R" chat 'Проанализируй новое поручение'
# Explicit authorization of a provider order; local first in adaptive mode.
python3 "$R" model-config --mode adaptive local=YOUR_LOCAL_MODEL gemini=YOUR_GEMINI_MODEL openai=YOUR_OPENAI_MODEL --confirm
python3 "$R" chat --allow-external 'Проанализируй это новое поручение'
python3 "$R" model-disable
```

Automatic fallback on missing key, rejected authorization or HTTP 429 (60-second cooldown), and unavailable local endpoint. Ambiguous cloud failures stop rather than resubmit and potentially double-charge. Private policy cannot contain cloud providers. The native Mac console offers a separate confirmation to send an unrecognized request to configured external models. Plans displayed as JSON require a separate confirmation. No cloud model called by default.

### 2. ChatGPT

`/draft-chatgpt <prompt>` remains a local browser/clipboard draft with manual submission. `/ask-chatgpt <prompt>` in the Mac console asks for confirmation, then sends to the explicitly configured OpenAI API model. The response is returned to Kelvin without executing instructions. CLI equivalent:

```sh
printf '%s' 'Проверь этот план' | python3 "$R" ask-chatgpt --confirm
```

Requires an OpenAI API key and model in policy. API billing is independent of a ChatGPT subscription. No website scraping, automatic extraction or UI submission. The official API is not the ChatGPT app's conversation history.

### 3. Telegram user-account monitoring

Optional dependency: `requirements-telegram.txt` pins Telethon 1.45.0; install and review dependencies in the same private virtual environment used to install the Runtime. Use a Telegram API ID/hash from your own developer account and create Keychain generic passwords `Kelvin Runtime Telegram API ID` and `Kelvin Runtime Telegram API Hash` with account `kelvin-local-runtime`. Login via interactive Terminal; Telegram code and 2FA are not passed through chat. The separate Telethon session file contains a sensitive authorization key, is restricted to the local user (0600) but is not application-encrypted; use FileVault, exclude it from shared archives and revoke via Telegram Devices when done. No bot token or existing Desktop/OpenClaw session is imported.

```sh
python3 "$R" telegram-account-login
python3 "$R" telegram-account-enable --chat YOUR_PRIVATE_PEER_ID --only-matches --confirm
# OR, after disabling existing scope, explicitly authorize all ordinary private peer chats:
python3 "$R" telegram-account-disable
python3 "$R" telegram-account-enable --all-private --only-matches --confirm
python3 "$R" telegram-account-status
python3 "$R" telegram-account-events
python3 "$R" telegram-account-disable
```

Private incoming ordinary cloud chats only; no secret chats, groups, channels, Saved Messages, bots or outgoing messages. Scans in bounded batches, with per-peer cursor and reconnect/backoff. The initial enable establishes a time boundary; historical messages are not intentionally imported. Polling is not instantaneous, Telegram outages/rate limits and initial backlog may delay or omit events; live coverage not verified. Message body is evaluated locally for RU/UZ/EN keywords and not persisted or sent to a model. Notifications contain counts/keyword flags; no client name, message text, reply, push to iPhone or semantic classifier. No automatic send or mark read. Explicitly authorize scope before enabling. `/account-events`, `/account-status`, `/account-stop` work in local console; natural monitor command resumes configured account scope.

### 4. Original iOS chat integration (optional)

The current repository has an iOS/iPadOS target only. Do not force it into macOS using unsupported frameworks. The Mac console is still the native engineering host; product Mac design and signed distribution remain separate. The original iOS chat now handles explicit `/mac ...` without a model. The command is saved in local-only conversation; no history is sent. Pairing token is in existing device-only workspace Keychain. Use a dedicated private workspace. On Mac, enable the companion only when needed. The bridge binds **127.0.0.1:8765**; remote access needs private Tailscale Serve, HTTPS and ACL restricted to your devices. Never use Funnel or public Cloudflare Tunnel. Verify existing Serve config before adding a proxy; do not overwrite another service.

1. In iOS Kelvin, Advanced connections → Kelvin Mac Runtime, copy the displayed workspace UUID. On Mac run `python3 "$R" bridge-pair UUID --confirm` (optional `--allow-launch` grants app/site opening; default read-only). Copy token directly to SecureField, never to chat.
2. Run `python3 Kelvin/MacRuntime/install_bridge.py` to register separate loopback LaunchAgent, or `python3 "$R" bridge-serve` in Terminal for a test. Configure private Tailscale Serve for port 8765 using `tailscale serve --bg 8765` only after confirming no conflicting existing route. Install Tailscale on both devices and configure HTTPS/ACL. The exact `.ts.net` HTTPS origin printed by Serve belongs in iOS settings. No public route is created by Kelvin.
3. Save pairing. Try `/mac /runtime`, `/mac /status`, `/mac /job 1` (use actual returned ID). The chat reports a queued ID, not success; check job result. Optional `--allow-launch` permits `/mac открой Telegram`. The bridge rejects arbitrary commands, model inference, GUI clicks, event logs, workflow modifications and other-workspace jobs. Durable request reservation prevents repeating an action on retry. Revocation: `python3 "$R" bridge-revoke`; remove iOS pairing and separately disable only your Serve mapping and companion LaunchAgent if no longer needed. On uncertain outcome verify locally, do not issue a new command as a retry.

This is single-owner/single-workspace pairing, not a multi-tenant remote agent. Tailscale is an added optional dependency chosen for the development deployment; not required for native Mac local use.

### 5. Merge and acceptance

The update was three-way merged onto `kepler-kelvin-main 4.zip`. It includes changes to `Kelvin/App/KelvinApp.swift`, `Kelvin/App/KelvinRoot.swift`, and `Kelvin/Sources/KelvinEngine/AppleVault.swift`, preserving the newer voice, learning, Vault and UI features. All other current repository files are unchanged. The ZIP is compatible with the existing automatic-unpack workflow's path policy; the optional Mac CI workflow is stored in `docs/kelvin-mac-autonomy-ci.yml` and will not run unless manually copied to `.github/workflows/kelvin-mac-autonomy.yml`. The manifest lists expected pre-update hashes. Do not apply if the checkout has changed in these paths. The old base-specific patch is not included.

Mac verification: `bash Kelvin/MacRuntime/verify-mac.sh`; separately check real foreground app launch, GUI Accessibility/Screen Recording, voice permission, sleep behavior, actual Telegram login and notification, local model server, configured API rejection/fallback and private iOS pairing. No operation should be reported successful until its outcome is observed. Update an already installed Runtime only after pausing and backing up the database/LaunchAgents; see README. The added manual GitHub workflow compiles native Mac binaries on a Mac runner but cannot grant real user permissions or test your personal computer. No production release claim.
