# Runtime contract

The `bouncer` plugin runs one skill (`skills/bouncer/SKILL.md`) and one set of scripts in three runtimes. A runtime is the agent that runs the Bouncer session: the Claude desktop app (`desktop`), the Claude Code CLI (`cli`) or Pi (`pi`). `bouncer_config.runtime()` and `isCli` in `hooks/register.tsx` select it. This file names what each runtime must give. `scripts/tests/conformance.sh` checks each must-have behaviour in each runtime, and `scripts/tests/conformance-faults.sh` checks that a fault in each one makes that test fail.

## Session operations

Each operation is a tool of the Claude desktop app; SKILL.md loads the ones marked "loaded at start" with one `ToolSearch` at Bouncer start. The other runtimes give it as a command of `bouncer-sessions` (`references/cli.md`), and Pi reads `references/pi.md` for what differs.

| Operation | Desktop | CLI | Pi |
|---|---|---|---|
| `list_sessions` | app tool, loaded at start | `list`, `route` | as CLI |
| `get_session` | app tool, loaded at start | `get <id>`, `get self` | as CLI |
| `start_session` | app tool, loaded at start | `start` (a Claude Code session in a Herdr pane) | `start` (a Pi session in a Herdr pane) |
| `send_message` | app tool, loaded at start | `send <id>` | as CLI |
| `clear_session` | app tool, loaded at start | `clear <id>` | as CLI |
| `set_session_title` | app tool, loaded at start | `title <id\|self>` | as CLI |
| `set_session_model` | app tool, loaded at start | `model <id>` | as CLI; the model as Pi names it |
| `set_session_effort` | app tool, loaded at start | `effort <id>` | as CLI; the effort is Pi's thinking level |
| `stop_session` | app tool | `stop <id>` | as CLI |
| `archive_session` | app tool, loaded at start | `archive <id>` | as CLI |
| `list_events` | app tool, loaded at start | `events <id>` | as CLI; the Pi session file |
| `open_session_in` | app tool | `open <id>` | as CLI |

## Must-have behaviours

| # | Behaviour | Desktop | CLI | Pi |
|---|---|---|---|---|
| M1 | The session's own mark gives the runtime in each command it runs | the app's host session id | `CLAUDECODE`, the entrypoint | `BOUNCER_RUNTIME=pi`, which the Pi extension sets in its process; a Claude Code mark that Pi inherits does not count |
| M2 | A malformed Bartender report gets exactly one correction, then the turn ends | the Stop hook (`bouncer-report --stop`) | the Stop hook | `agent_before_settle`, which gives `bouncer-report --stop` the same event |
| M3 | Each Bartender turn end gives exactly one turn-end note | the app writes it | `bouncer-sessions _turn-end` adds one line to `notes.jsonl` | as CLI, from `agent_before_settle` |
| M4 | A batch of notes wakes the Bouncer once, with its digest; a note that needs nothing and a quiet key wake it never; no timer wakes the model | the app delivers its notes (`bouncer-watch` prints none) | the plugin monitor `bouncer-watch` prints one line a batch | the Pi extension runs `bouncer-watch` and sends one message with the `bouncer-note` digest, adds the question line and sets the titles |
| M5 | Each session operation above exists, and `start` runs the Bartender in the runtime's agent with the model, the effort and a session id that the record holds | the app's tools, which SKILL.md loads | `herdr agent start --kind claude ... --permission-mode auto` | `herdr agent start --kind pi ... --session-id <id> --model <Pi model> --thinking <effort> -e <plugin>` |
| M6 | One Bouncer a key: the runtime's session id holds the key, and `bouncer-preflight` refuses another session | `CLAUDE_CODE_SESSION_ID` | `CLAUDE_CODE_SESSION_ID` | `PI_SESSION_ID` |
| M7 | An assigned Bartender cannot wait in a foreground loop, and only the user's yes lets an outward action run | `wait-guard` (PreToolUse); auto mode | `wait-guard`; auto mode | `tool_call`, which runs `wait-guard` and refuses `git push` and each `gh` write in a Bartender; in the Bouncer it runs such a command with no question only when a grant names the ticket and the action, else the user confirms the exact command |

The band and the pane (`references/band.md`) are Claude Code only.
