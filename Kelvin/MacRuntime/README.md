# Kelvin Local Autonomy — cumulative engineering source

## Instant Learning Blocks 01 + 02

See [cumulative release and Mac acceptance (Russian)](../../docs/instant-learning/BLOCK-02.md) for opt-in demonstration recording, parameterized replay, reviewed repairs, chains, suggestions and limitations. Native acceptance is pending. Block 01 documentation is historical.

Independent local execution service and native Mac engineering console. No LLM or OpenClaw is required for recognized skills, schedules, workflows, local GUI primitives, or authorized service monitoring. Network services still require internet access and scoped authorization. This source is **not a signed/notarized product release, not the iOS TestFlight update, and not a claim of complete arbitrary computer-use autonomy**. Native build and end-to-end Mac acceptance are outstanding. The cumulative source now includes a three-file iOS chat/pairing integration, with no redesign, backend, bundle ID or OpenClaw changes. See REMAINING.md for the new interfaces and merge instructions. See `ACCEPTANCE.md` for verification and limits.

## Requirements and first installation

macOS 14+, Intel or Apple Silicon, Xcode command-line tools/SDK with ScreenCaptureKit support, Python 3.9+ with working TLS certificates, regular logged-in account (no sudo). Run from the repository root. The build scripts ad-hoc sign local binaries only. A final product needs stable Developer ID signing, appropriate permission UX, and notarization.

```sh
bash Kelvin/MacRuntime/verify-mac.sh
python3 Kelvin/MacRuntime/install.py
R="$HOME/Library/Application Support/Kelvin/MacRuntime/kelvin_runtime.py"
python3 "$R" status
python3 "$R" chat 'Кельвин, проверь MacBook!'
python3 "$R" chat '/jobs'
open 'Kelvin/MacRuntime/Native/build/Kelvin Local Console.app'
```

The fresh installer refuses to overwrite a pre-existing service or installed files. `ac.kelvin.local-runtime` starts at login and restarts on exit, independent of OpenClaw. `worker_recent` is a heartbeat, not proof of all service integrations. The Mac must be awake and logged in; GUI tasks require an interactive session. No sleep, login, or system security settings are modified. On first use grant Accessibility and Screen Recording to the locally built helper as macOS requires. Check permissions with `python3 "$R" native permissions`. The helper uses native Accessibility, CoreGraphics, ScreenCaptureKit and Vision. macOS may attribute permission prompts to the launching host; re-signing/rebuilding can require reapproval. The console is a separate engineering host, not the approved product design. Speech only runs if on-device Russian recognition is available; the user reviews transcribed text before submission. No always-listening wake word. Manual typing is always available. The console polls job results for 60 seconds; the durable worker continues longer jobs after the UI closes.

## Commands, local routing and workflows

```sh
python3 "$R" chat 'Открой Telegram'
python3 "$R" chat 'Кельвин, открой Telegram и ChatGPT.'
python3 "$R" chat 'Проверь MacBook и открой Safari'
python3 "$R" chat '/every 300 /status'
python3 "$R" chat '/schedules'
python3 "$R" chat '/job 1'   # replace with returned job ID
python3 "$R" chat '/jobs'
python3 "$R" chat '/runtime'
python3 "$R" workflow-save morning '/status' '/site cloudflare' --confirm
python3 "$R" chat 'Выполни сценарий morning'
python3 "$R" chat '/workflow-history'
python3 "$R" workflow-learn checks 1 --confirm # only actual successful read-only job IDs
python3 "$R" chat '/workflows'
```

Grammar is deliberately bounded RU/EN aliases, including spoken Kelvin prefix, exact skills and up to eight recognized steps. Unknown mixed plans are not partially executed. `/open telegram`, `/open safari`, `/open finder`, `/open xcode`, `/open chatgpt`, `/site chatgpt`, `/site cloudflare`, `/site appstore`, `/site github`, `/status`, `/github`, `/cloudflare`, `/asc` are supported. Direct `submit` from the initial checkpoint remains available. Queue acceptance is not success; open requests confirm OS acceptance only. Workflow plans are snapshotted in the durable queue; learned workflows are explicitly saved from successful read-only jobs, or manually reviewed skill sequences. No automatic learning of arbitrary UI sequences or model-generated code. A failed step stops the workflow. Interrupted steps are not replayed automatically, and completed steps are recorded. Recurring tasks allow only read-only status/API skills (60–86400 seconds); missed intervals are skipped. Cancel scheduled work via `unschedule ID`, pending jobs via `cancel ID`. The existing `status` / `jobs` CLI aliases are retained.

## Native computer control

The GUI helper checks the foreground bundle identifier against a fixed allowlist, uses native Accessibility to inspect roles and validate a target before clicking, and captures a selected foreground window for local OCR only. Capture pixels are kept in memory, not a screenshot file. OCR output can contain private data; it is returned only to the local caller, not persisted in the worker journal or sent to a model. Explicit local approval is required for GUI commands. Coordinates are normalized to the target window (0..1). In-flight clicks and typing may have effects and cannot be undone; the helper verifies delivery prerequisites, not the semantic effect of a button click. The helper intentionally does not implement arbitrary browser JavaScript, global surveillance, passwords, Return/submit, or destructive shortcuts.

From the console enter `/inspect safari`, `/ocr safari`, `/click safari 0.4 0.5`, `/key safari tab`, `/type textedit Hello Kelvin`, `/browser-open chatgpt`, `/browser-status safari`. Review and confirm. For foreground-only operations, switch to the named application during the five-second delay. `type` supports TextEdit and draft-only entry into an accessible normal text area of the approved Telegram or native ChatGPT app; control characters are refused, no Return is posted. Apps that expose no suitable accessibility element fail safely. Browser navigation opens a known site in Safari and checks for the expected host among accessible web areas; not proof of login, top-level URL, or page transaction. A mismatch is reported, not silently treated as success. Other browsers can be opened manually but not verified by that helper. For CLI use, keep target foreground (e.g. call after an explicit shell delay), and run the exact equivalent:

```sh
python3 "$R" native --confirm browser-open chatgpt
python3 "$R" native --confirm inspect safari
python3 "$R" native --confirm ocr safari
python3 "$R" native --confirm click safari 0.4 0.5
python3 "$R" native --confirm key safari tab
printf '%s' 'Hello Kelvin' | python3 "$R" native --confirm type textedit
```

The chat command `/draft-chatgpt your request` returns a confirmation plan. On approval it opens the official site and copies the reviewed prompt to the Mac clipboard. Paste, inspect and manually submit. No automated scraping, extraction, account operation, or harvesting answers from ChatGPT. Clipboard may sync; use nonsensitive data and clear it afterwards. CLI equivalent: `printf '%s' 'Review my build' | python3 "$R" chatgpt-draft --confirm`. No prompt is persisted in the runtime database. Arbitrary autonomous operation of an unfamiliar UI without a model is not claimed.

## Read-only service integrations

Create Generic Password entries in macOS Keychain Access (login keychain), account `kelvin-local-runtime`, with exact service names below. Use scoped credentials and allow only the required access. Do not paste secrets into chat, command arguments, logs, or repository.

| Service name | Credential | Skill |
|---|---|---|
| Kelvin Runtime GitHub | Fine-grained token, Actions read for selected repo | `/github OWNER/REPO FULL_40_CHAR_SHA` |
| Kelvin Runtime Cloudflare | API token, selected zone Zone read | `/cloudflare 32_CHAR_ZONE_ID` |
| Kelvin Runtime ASC Key ID | App Store Connect team API key ID | `/asc APP_NUMERIC_ID` |
| Kelvin Runtime ASC Issuer | Team issuer UUID | `/asc APP_NUMERIC_ID` |
| Kelvin Runtime ASC Private Key | Complete PKCS#8 P-256 .p8 text | `/asc APP_NUMERIC_ID` |
| Kelvin Runtime Telegram | Dedicated BotFather token | monitoring below |

App Store Connect uses short-lived ES256 JWT signing through a private anonymous pipe to system OpenSSL, read-only `GET /v1/builds`; the credential is never stored in the journal. Use an API key with the minimum available read role (check Apple role permissions for your account). This reports build processing state, not TestFlight availability or approval. GitHub reports returned runs for a specific commit; Cloudflare zone status is not an uptime probe. No deployments, writes, purchases or production modifications are automated by these skills. No arbitrary shell, mutable API operations, or automatic execution of model output.

## Telegram monitoring

Create a separate dedicated bot (not the existing Kelvin/OpenClaw bot, no other poller/webhook using this token). Connect to Telegram Business for permitted business chats; alternatively explicitly choose chats that already communicate with this bot. Access is strictly limited to the chosen connection and incoming peers. No reading arbitrary personal account history. Obtain actual connection/chat IDs through your authorized integration. Configure explicitly from CLI:

```sh
python3 "$R" telegram-enable --chat 123456789
# OR business scope, replace ID; choose one only:
python3 "$R" telegram-enable --business-connection CONNECTION_ID --all-business-chats --only-matches
python3 "$R" chat 'Новые сообщения клиентов'
python3 "$R" chat 'Останови мониторинг'
python3 "$R" chat 'Следи за сообщениями клиентов iumrah'
```

The last command re-enables an existing authorized scope only. Disable before changing scope. Polls roughly every five seconds when idle, backs off on errors. Initial polling may include unconsumed historical bot updates. Deduplication is transactional by update ID, and offset survives restarts. Text is examined in memory using a small RU/UZ/EN keyword dictionary, not semantic understanding. Only numeric chat/update IDs, timestamps and keyword-match flag are stored; no message bodies. Local notification gives number of new eligible messages and keyword matches, not a paraphrase or full client name. Notifications can be coalesced or repeated after crash; actual macOS notification permission/delivery is unverified. No automatic replies or iPhone push. Do not expose the journal publicly.

## Optional OpenClaw handoff (explicit, separate)

Unknown requests return `needs_intelligence` and are not forwarded automatically. If desired, manually review the exact text and choose an existing trusted OpenClaw executable on your Mac. The explicit CLI handoff invokes `openclaw agent --message` with a single argument; no conversation history, screenshots, Telegram data or vault data are appended. Existing Gateway permissions and configured tools still apply, so review them before use. No automatic retry, no command execution from the returned model text. Do not enable broad exec permissions. This adapter is not a tested Gateway wire-protocol integration or automated provider failover. The native console currently exposes local routing and shows the unresolved request; this external handoff is CLI-only.

```sh
# First inspect `command -v openclaw` and existing Gateway policies.
printf '%s' 'Explain these public error messages' | python3 "$R" delegate --executable /absolute/path/to/openclaw --confirm
```

`OpenClaw/kelvin-local/SKILL.md` is an optional read-only health skill. Install only after reviewing your agent workspace and exec approvals. Do not automatically modify the existing Gateway. See https://docs.openclaw.ai/tools/creating-skills and https://docs.openclaw.ai/tools/exec-approvals. The direct local chat path does not require Gateway or any LLM.

## Pause, recovery, updates and privacy

```sh
python3 "$R" chat '/pause'  # stops new claims, schedules, polling; in-flight effects can finish
python3 "$R" cancel 1        # replace with actual queued job ID
python3 "$R" chat '/resume'
launchctl bootout "gui/$(id -u)/ac.kelvin.local-runtime"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/ac.kelvin.local-runtime.plist"
```

Only stop this label, never kill the existing OpenClaw/Kelvin services. Pause does not undo an action or instantly terminate an in-flight subprocess. Single-worker and GUI locks serialize runtime jobs and GUI primitives. Another process with your own macOS UID is outside this security boundary. SQLite is owner-only, not app-level encrypted; enable FileVault. Journal/event metadata expire after 30 days during worker operation; stored workflow definitions remain until explicitly removed with `workflow-delete NAME --confirm`. No inbound listener, no sudo, no external model key, no automatic public sharing. This is one user/profile; future production workspace isolation must be reviewed.

If the old checkpoint was actually installed, do not rerun the fresh installer over it. Pause and boot out only this LaunchAgent, back up the complete private runtime directory including the closed SQLite journal and plist, build the new helper, review and update the installed `kelvin_runtime.py`, `autonomy.py`, `asc.py`, `intelligence.py`, `telegram_account.py`, `bridge.py`, `learning.py`, `adaptive_learning.py`, `kelvin-computer` files with private permissions, then bootstrap and resume. The old database schema is retained; workflow tables are added lazily. Never reset keys or delete the database. If bootstrap failed, inspect `worker.err.log`, check the exact installed Python path and permissions, and repair deliberately. No silent automatic upgrade. For removal, boot out this label, remove only its plist and reviewed installed files, and retain the DB unless intentionally removing it. Revoke credentials/Telegram access separately.

## Integration and merge

All files are under `Kelvin/MacRuntime/`. `Native/LocalChatBridge.swift` is a typed local Process adapter for the future Mac product UI; `Native/LocalConsole.swift` is a separate engineering console, not part of the existing iOS target. iPhone cannot use Mac `Process`; the new optional private companion bridge provides a limited explicit `/mac` route in the original iOS chat. See REMAINING.md. Never expose the local database or control interface via a public Cloudflare tunnel. Do not overwrite the interface branch with an old full-repository ZIP. Use the supplied cumulative overlay archive, original-file patch and manifest; compare base hashes and three-way merge the three modified iOS files. This source archive is intentionally not named `kelvin-update-*` and must not be uploaded to the automatic TestFlight unpack workflow as a finished release.
