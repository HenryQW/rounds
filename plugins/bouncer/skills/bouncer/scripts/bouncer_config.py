"""Resolve a Bouncer option for shell scripts that run outside the plugin hook, and the runtime they run in."""

import json
import os
import re
from pathlib import Path


def plugin_option(name):
    config_dir = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    try:
        with (config_dir / "settings.json").open() as settings:
            configs = json.load(settings).get("pluginConfigs", {})
    except (OSError, ValueError):
        configs = {}
    options = next((config.get("options", {}) for key, config in configs.items() if key.startswith("bouncer@")), {})
    value = str(options.get(name, "")).strip()
    if value:
        return value
    manifest = Path(__file__).resolve().parents[3] / ".claude-plugin" / "plugin.json"
    with manifest.open() as defaults:
        return json.load(defaults)["userConfig"][name]["default"]


def runtime():
    """desktop: the Claude desktop app runs the session and gives the ccd session tools. cli: any other Claude Code
    session (a terminal, a headless run), where bouncer-sessions stands in for those tools. $BOUNCER_RUNTIME (desktop
    or cli) wins. Else the app's own marks say desktop: its host session id, or its entrypoint name. Else a Claude Code
    session ($CLAUDECODE, or the CLI's entrypoint name) is cli. With no mark at all the answer is desktop."""
    forced = os.environ.get("BOUNCER_RUNTIME", "")
    if forced in ("desktop", "cli"):
        return forced
    entry = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    if re.fullmatch(r"local_[\w-]+", os.environ.get("CLAUDE_CODE_HOST_SESSION_ID", "")) or entry.startswith("claude-desktop"):
        return "desktop"
    return "cli" if os.environ.get("CLAUDECODE") == "1" or entry in ("cli", "sdk-cli") else "desktop"
