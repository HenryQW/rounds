"""Resolve a Bouncer option for shell scripts that run outside the plugin hook, the runtime they run in, and the session id."""

import json
import os
import re
from pathlib import Path


def plugin_option(name):
    """The plugin options of Claude Code's settings; in Pi only <Pi agent folder>/config/bouncer.json
    ({"options": {...}}), as Claude Code's options name the setup of Claude Code sessions. Then the manifest default."""
    if runtime() == "pi":
        path, key = Path(os.environ.get("PI_CODING_AGENT_DIR") or Path.home() / ".pi/agent") / "config/bouncer.json", None
    else:
        path, key = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "settings.json", "pluginConfigs"
    try:
        with path.open() as f:
            raw = json.load(f)
    except (OSError, ValueError):
        raw = {}
    configs = raw.get(key, {}) if key else {"bouncer@pi": raw}
    options = next((config.get("options", {}) for k, config in configs.items() if k.startswith("bouncer@")), {})
    value = str(options.get(name, "")).strip()
    if value:
        return value
    manifest = Path(__file__).resolve().parents[3] / ".claude-plugin" / "plugin.json"
    with manifest.open() as defaults:
        return json.load(defaults)["userConfig"].get(name, {}).get("default", "")   # pi_models is a Pi option only


def runtime():
    """desktop: the Claude desktop app runs the session and gives the ccd session tools. cli: any other Claude Code
    session (a terminal, a headless run), where bouncer-sessions stands in for those tools. pi: a Pi session, where
    bouncer-sessions stands in for them too and the plugin's Pi extension (pi/extension.ts) stands in for the hooks.
    $BOUNCER_RUNTIME (desktop, cli or pi) wins. Pi is only ever this value: the Pi extension sets it in its own process,
    and so in each command of the session, so a Claude Code mark that a Pi session inherits from the shell that started
    it does not count. Else the app's own marks say desktop: its host session id, or its entrypoint name. Else a Claude
    Code session ($CLAUDECODE, or the CLI's entrypoint name) is cli. With no mark at all the answer is desktop."""
    forced = os.environ.get("BOUNCER_RUNTIME", "")
    if forced in ("desktop", "cli", "pi"):
        return forced
    entry = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    if re.fullmatch(r"local_[\w-]+", os.environ.get("CLAUDE_CODE_HOST_SESSION_ID", "")) or entry.startswith("claude-desktop"):
        return "desktop"
    return "cli" if os.environ.get("CLAUDECODE") == "1" or entry in ("cli", "sdk-cli") else "desktop"


def session_id():
    """The engine id of this session: Pi's own id in Pi, else Claude Code's."""
    return os.environ.get("PI_SESSION_ID" if runtime() == "pi" else "CLAUDE_CODE_SESSION_ID", "")
