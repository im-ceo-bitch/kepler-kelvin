# Acceptance status — Kelvin Local Autonomy

## Verified in the available Linux environment

- 36 Python tests: SQLite durability, recovery, recurring tasks, exact/compound intent routing, no model calls on local path, workflow snapshots, stop on errors and between steps, chat results, GUI lock, approval checks, mock native helper/browser/API behavior, Telegram scope and deduplication, actual local OpenSSL JWT signing.
- Swift source syntax parsing for the native helper and console, Linux Swift type-check of `LocalChatBridge.swift`, Bash syntax checks. This is not a macOS SDK compile.
- Original archive files are unchanged; cumulative update is add-only.

## Real Mac acceptance (not executed here)

Run `verify-mac.sh` on a macOS 14+ machine. Confirm actual build of both helper and console, then fresh installation or reviewed migration. Test launchd heartbeat/restart and no model configuration. Run `/status`, then close console and observe recurrence. Grant Accessibility and Screen Recording in System Settings; open Safari, use `/inspect`, `/ocr` and a safe click on an inert element. In TextEdit create a test document and verify draft typing and keyboard navigation. Open known sites and check host verification. Test the voice button only with on-device RU recognition available, then review and submit transcript. Test Telegram with a dedicated bot/authorized business connection and two different chats; confirm scope, deduplication, notifications and restart. Set least-privilege test credentials and check GitHub/Cloudflare/ASC read-only requests. Pause and test that new jobs do not start. Verify no app/keys/service modifications outside the approved scope. Use temporary test data, not production transactions. Review optional OpenClaw handoff only with existing scoped tool approvals and public test input.

## Remaining product gaps (do not call this a finished release)

- No arbitrary computer-agent semantic reasoning without an LLM, no generalized self-learning of GUI workflows. Deterministic intent grammar and reviewed fixed workflows only.
- GUI OCR/input primitives are implemented, but real GUI effects, focus, TCC permissions, voice and Swift macOS compilation must be verified on an actual Mac. Current browser verification is limited to accessible web-area hosts. Native text input is draft-only and constrained.
- Telegram is limited to bot-authorized chats, not all personal Telegram history; notifications contain counts/keyword flags only.
- No auto-submission/extraction via ChatGPT consumer UI. Draft and manual submit only.
- Existing iOS product UI and the future production Mac UI are not integrated; standalone engineering console and bridge are provided. No remote iPhone pairing, multi-workspace isolation, Developer ID notarized distribution, or production update installer.
- OpenClaw CLI handoff is explicit and unverified against installed Gateway; no automatic provider failover, no locally hosted general-purpose language model, no Cloudflare/ASC production mutations.

The archive is a cumulative engineering source handoff for continued integration and Mac validation, not a completed production release or TestFlight ZIP.
