#!/usr/bin/env python3
"""Kelvin migration inventory, deterministic and read-only on the legacy installation.
No model calls, network calls, token/keychain reads, command arguments, logs, or deletion.
Only configured names and presence/state metadata are emitted; not proof of functional parity.
"""
import argparse
import datetime as dt
import json
import os
import pathlib
import plistlib
import re
import shutil
import stat
import subprocess
import sys
from xml.parsers.expat import ExpatError

MAX_CONFIG = 4 * 1024 * 1024
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$")
TOOLS = ("openclaw", "cargo", "rustc", "codex", "claude", "gemini", "git", "gh",
         "wrangler", "xcodebuild", "xcrun", "swift", "node", "python3", "peekaboo")
KNOWN_SERVICES = (
    "ai.salesengine.scheduler", "ai.kelvin.watchdog", "ai.kelvin.connect",
    "ai.salesengine.runtime", "ai.kelvin.remote-fallback", "ai.openclaw.gateway",
    "ai.kelvin.connect.secondary",
)
KNOWN_WORKSPACES = ("workspace", "workspace-kelvin-engineer")
KNOWN_COMPONENTS = {
    "engine": "engine/cli.mjs",
    "engine_plugin": "engine/plugin/package.json",
    "gateway_v2": "engine/gateway-v2/README.md",
    "remote_control": "remote-control/cli.mjs",
    "remote_fallback": "remote-control/fallback/bot.mjs",
    "engine_watchdog": "engine/watchdog.mjs",
    "chatplace_watcher": "scripts/chatplace-inbox-watch.js",
    "speech": "scripts/stt-whisper.sh",
    "native_ui": "kelvin-native-ui/Package.swift",
    "agent_instructions": "AGENTS.md",
    "user_profile": "USER.md",
    "memory": "MEMORY.md",
}
CAPABILITY_IDS = (
    "durable_tasks", "codex_subscription", "claude_subscription", "gemini_fallback",
    "agent_routing", "browser_profiles", "native_mac_control", "file_project_tools",
    "github_cloudflare", "xcode_simulator", "telegram_chatplace", "mcp_skills_plugins",
    "schedule_watchdog", "memory_history", "sales_agents", "legacy_connect",
    "background_worker", "backup_restore", "sleep_reconnect", "single_executor",
)
def names(values):
    return sorted({v for v in values if isinstance(v, str) and NAME.fullmatch(v)})

def keys(obj):
    return names(obj.keys()) if isinstance(obj, dict) else []

def child(obj, *path):
    for part in path:
        if not isinstance(obj, dict):
            return None
        obj = obj.get(part)
    return obj

def regular_json(path):
    # Reject symlinks and unusual file types, never dump parse errors (they may contain secrets).
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_CONFIG:
                return None, "unsupported"
            with os.fdopen(fd, "rb", closefd=False) as stream:
                content = stream.read(MAX_CONFIG + 1)
            if len(content) > MAX_CONFIG:
                return None, "unsupported"
            val = json.loads(content)
            return (val, "parsed") if isinstance(val, dict) else (None, "unsupported")
        finally:
            os.close(fd)
    except FileNotFoundError:
        return None, "missing"
    except (OSError, ValueError):
        return None, "unreadable_or_unsupported"

def configured_inventory(root):
    if root.is_symlink():
        return {"state": "symlink_requires_local_review"}
    config, state = regular_json(root / "openclaw.json")
    cfg = {"state": state}
    if not config:
        return cfg
    agents = child(config, "agents", "list")
    cfg["agents"] = names(x.get("id") for x in agents if isinstance(x, dict)) if isinstance(agents, list) else []
    cfg["plugin_entries"] = keys(child(config, "plugins", "entries"))
    cfg["channels"] = keys(child(config, "channels"))
    cfg["browser_profiles"] = keys(child(config, "browser", "profiles"))
    cfg["model_providers"] = keys(child(config, "models", "providers"))
    cfg["mcp_server_names"] = names(keys(child(config, "mcpServers")) + keys(child(config, "mcp", "servers")))
    cfg["binding_count"] = len(config["bindings"]) if isinstance(config.get("bindings"), list) else None
    # Explicit allowlist: never return configuration values or arbitrary nested keys.
    return cfg

def directories(path):
    try:
        if path.is_symlink() or not path.is_dir():
            return []
        return names(p.name for p in path.iterdir() if not p.is_symlink() and p.is_dir())
    except OSError:
        return []

def exists_nonsymlink(path):
    return not path.is_symlink() and path.is_file()

def workspace_inventory(root):
    if root.is_symlink():
        return {}
    # Include conventional named workspaces, including newly configured local workspaces.
    workspace_names = names(list(KNOWN_WORKSPACES) + [
        n for n in directories(root) if n.startswith("workspace-")
    ])
    out = {}
    for name in workspace_names:
        folder = root / name
        if not folder.is_dir() or folder.is_symlink():
            continue
        skills = [n for n in directories(folder / "skills") if
                  exists_nonsymlink(folder / "skills" / n / "SKILL.md")]
        out[name] = {"skills": skills, "components": {
            k: exists_nonsymlink(folder / v) for k, v in KNOWN_COMPONENTS.items()
        }}
    return out

def launch_label(path):
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_CONFIG:
                return None
            with os.fdopen(fd, "rb", closefd=False) as stream:
                value = plistlib.loads(stream.read(MAX_CONFIG+1))
            label = value.get("Label") if isinstance(value, dict) else None
            if isinstance(label, str) and NAME.fullmatch(label) and (
                    label in KNOWN_SERVICES or any(t in label.lower() for t in ("openclaw", "kelvin", "salesengine"))):
                return label
        finally:
            os.close(fd)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
        pass
    return None

def service_inventory(home, mac):
    installed = {}
    for folder, domain in (
        (home / "Library/LaunchAgents", "gui"),
        (pathlib.Path("/Library/LaunchAgents"), "gui"),
        (pathlib.Path("/Library/LaunchDaemons"), "system"),
    ):
        if domain == "system" and not mac:
            continue
        try:
            if folder.is_symlink():
                continue
            for p in folder.glob("*.plist"):
                label = launch_label(p)
                if label:
                    installed.setdefault(label, set()).add(domain)
        except OSError:
            pass
    result = {}
    for label in sorted(set(KNOWN_SERVICES) | set(installed)):
        states = {}
        for domain in sorted(installed.get(label, {"gui"})):
            state = "not_checked"
            if mac:
                target = f"gui/{os.getuid()}/{label}" if domain == "gui" else f"system/{label}"
                try:
                    # launchctl print may contain environment/arguments. Keep all raw output local.
                    proc = subprocess.run(["/bin/launchctl", "print", target],
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=4, check=False)
                    if proc.returncode == 0:
                        match = re.search(rb"(?m)^\s*state = ([a-zA-Z -]+)\s*$", proc.stdout)
                        val = match.group(1).decode("ascii").strip() if match else ""
                        state = val if val in {"running", "waiting", "not running", "exited",
                            "spawn scheduled", "active", "inactive"} else "loaded_state_unknown"
                    else:
                        state = "not_observed_loaded"
                except (OSError, subprocess.TimeoutExpired):
                    state = "query_unavailable"
            states[domain] = state
        result[label] = {"plist_present": bool(installed.get(label)), "domains": states}
    return result

def build_report(home, mac):
    root = home / ".openclaw"
    tool_dirs = [home / ".local/bin", home / ".cargo/bin", home / ".npm-global/bin",
        pathlib.Path("/opt/homebrew/bin"), pathlib.Path("/usr/local/bin"), pathlib.Path("/usr/bin"), pathlib.Path("/bin")]
    review = home / "Library/Application Support/Kelvin/Engine/1.0.0/bin/kelvin-engine"
    return {
        "schema": "kelvin-migration-preflight-v1",
        "generated_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "platform": "macOS" if mac else sys.platform,
        "architecture": os.uname().machine,
        "legacy_root_present": root.is_dir(),
        "legacy_root_symlink": root.is_symlink(),
        "configuration": configured_inventory(root),
        "workspaces": workspace_inventory(root),
        "agent_directories": directories(root / "agents") if not root.is_symlink() else [],
        "services": service_inventory(home, mac),
        "tools": {t: {"installed_in_known_path": bool(
            any(os.access(d / t, os.X_OK) and (d / t).is_file() for d in tool_dirs) or shutil.which(t)
        ), "execution_verified": False} for t in TOOLS},
        "kelvin_review_binary_present": review.is_file() and not review.is_symlink() and os.access(review, os.X_OK),
        "capabilities": {k: "requires_acceptance" for k in CAPABILITY_IDS},
        "live_functional_parity_verified": False,
        "cutover_ready": False,
        "legacy_removal_allowed": False,
        "limitations": ["Configured names are not proof of active behavior.",
            "No model inference, credentials, queues, browser sessions, logs or memory contents were read.",
            "Service state is a momentary observation; no routing or permission is verified.",
            "Custom paths, runtime schemas and alternate workspaces require local review."],
    }

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--output", type=pathlib.Path, help="Create a new private JSON report (never overwrite).")
    args = p.parse_args()
    if sys.platform != "darwin":
        p.error("Run the preflight on the actual Mac; non-Mac inventory is not useful.")
    report = build_report(pathlib.Path.home(), True)
    data = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        # Exclusive creation; never overwrite an existing report or follow a symlink.
        fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        print("Private preflight report created. Review before sharing; no cutover authorized.")
    else:
        sys.stdout.write(data)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
