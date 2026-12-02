---
name: kelvin-team
description: Read Kelvin's OpenMausBot team and explicitly delegate reviewed tasks to authorized specialist agents.
---
# Kelvin team — external runtime only

This skill is optional and intended only for the central Kelvin agent, not for subordinate agents or a shared workspace. Install it in the authorized existing OpenClaw workspace after Block 01 is installed, started and bound. It uses the original OpenMausBot external-runtime capability, not owner authorization. Do not copy any credential into OpenClaw configuration, prompts or messages.

Use the absolute installed Python 3 interpreter and fixed script path `$HOME/Library/Application Support/Kelvin/MultiAgent/team.py`. Only the following operations are supported for this skill:

- `status`: check matching local server PID, version and OSS edition.
- `peers`: read the manager's permitted roster. Never invent an agent or substitute a different provider.
- `assignment ID`: read a prior assignment's outcome; no ID lists outstanding assignments.
- `delegate BOT_ID --confirm`: only after the user explicitly approved the recipient and exact task. Send that task as stdin to the fixed executable; never interpolate user text, model output, IDs or a prompt into a shell command. Multiple distinct approved bot IDs (up to four) can be passed as separate arguments. A successful receipt is not completion. Never retry a POST automatically after an error or timeout: consult assignment status first.

Prefer the installed original MCP proxy (`team.py mcp`) when the existing OpenClaw installation supports a trusted local stdio MCP client, with the same reviewed authorization policy. The upstream external capability can list peers, delegate and check assignments only; it cannot create bots, modify provider credentials, approve unsafe operations or change settings. Do not invoke owner pairing, bind/revoke, install, service or configuration commands from this skill. Do not expose the runtime port on LAN or the internet; do not forward Vault, passwords, auth tokens, session cookies or private chats to a worker. No broad host exec or permission changes. If the tool is unavailable, report the exact limitation and do not fake progress.

## Block 02 — owner-reviewed hiring

When the user asks Kelvin to create a new specialist, prepare a proposal, not an administrative API call. Ask the owner to select an actual available `instanceId` and `model` from `manage.py models` (do not guess an ID or claim a provider is authenticated). Return one JSON object containing exactly `name`, `title`, `instanceId`, `model`, and `instructions`. The owner saves/reviews it locally and runs `manage.py apply-proposal FILE --confirm` in the interactive owner terminal. Do not run `manage.py`, ask for the owner session token, or read private runtime files. Only report the bot created after the owner sees the real receipt and the bot appears in `peers`. Continue to use `team.py delegate` and `assignment` for execution. Do not send the same instruction to a direct room and via delegation.
