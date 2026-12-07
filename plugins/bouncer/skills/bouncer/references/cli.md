<!-- On-demand part of SKILL.md (the bouncer skill). ${CLAUDE_SKILL_DIR} is the folder of SKILL.md; write its real path. Section names in quotes are sections of SKILL.md. -->
# Claude Code CLI
The workflow of SKILL.md holds as it is. Only the session tools differ: a Bartender is a record of `${CLAUDE_SKILL_DIR}/scripts/bouncer-sessions`, and an interactive Claude Code session in a Herdr pane of its own, in its worktree. Bartenders need Herdr (the `herdr` check of `bouncer-preflight`). Never run a Bartender turn as `claude -p`: a headless run draws the user's plan limits about two times faster. Where SKILL.md or another reference names a tool of the Claude desktop app, run the command of this table. A lane Bouncer puts `BOUNCER_LANE=<lane>` before it, as for every script. A command that changes state goes alone in its message ("A state-changing call goes alone").

| Desktop tool | Command (`bouncer-sessions ...`) |
|---|---|
| `ToolSearch` for the session tools | None: skip it |
| `list_sessions {"linked": true}` | `list`. The `bartenders` part of `bouncer-start` is the same list, and gives the stale check its `--turn` values |
| `list_sessions`, then `bouncer-route` | `route <TICKET> <repo> [--type Skill\|Cleanup] [--cap <n>]`: one call that prints the `action` |
| `list_sessions` to find another Bouncer of your key | None: the `one-bouncer` line of `bouncer-preflight` says it |
| `get_session` | `get <id>`: its `state` is what Herdr says of the session (`idle`, `working`, `blocked`, `done`, `unknown`, or `none` with no live session). `get self` for your own title |
| `start_session`, then the model, the effort and the title | `bouncer-assign <7 arguments> \| bouncer-sessions start --assigned`: one call. It makes the worktree, starts the session in a Herdr tab and prints the session id (`cli_<8 hex>`). `title: none`: add `--title "<title>"`. A second line, `It waits at a dialog of its start`: tell the user to answer it in the pane (`<TICKET>: open`); the brief goes by itself |
| "Reset and assign", step 4 | `bouncer-assign <7 arguments> \| bouncer-sessions send <id> --assigned`: one call for the model, the effort, the title and the brief |
| `send_message` | `printf '%s' "<text>" \| bouncer-sessions send <id>`. While that Bartender's turn runs, the message waits and is its next turn |
| `clear_session` | `clear <id>`. It closes the Bartender's pane, and the next message starts a new Claude session. It is never refused for an idle Bartender, so `--drop` is not needed |
| `set_session_title` | `title <id> "<title>"`. Your own: `title self "<title>"`; `bouncer-start` sets it at start |
| `set_session_model`, `set_session_effort` | `model <id> <model id>`, `effort <id> <effort>`. An idle Bartender starts again in a new pane with the new value and keeps its context; one that works does so after its turn end. Never type `/model`, `/effort` or another command of Claude Code into a Bartender |
| `stop_session` | `stop <id>` (Esc in its pane) |
| `archive_session` | `archive <id>` (it closes the pane) |
| `list_events` | `events <id>` prints the transcript path (final acceptance only) |
| `bouncer-session last <session id>` | The same call with the `cli_` id |
| `open_session_in` (`<TICKET>: open`) | `open <id>`: it shows the Bartender's pane in Herdr. With no live session it prints a command (`cd <worktree> && claude --resume <id>`): give the user that command. The band does both itself |
| `mcp__ccd_pr__bind_pr`, `mcp__ccd_pr__set_monitor` | None: the brief tells the Bartender to watch its PR inside its turn. Send it the PR URL as before |
| The turn-end question box (`wrap_up`) | None: ask every open question in your reply |

Deltas:
- **Turn-end notes.** The plugin wakes you when a Bartender's turn ends. Your prompt is then the note of each Bartender that ended a turn (`The session "<title>" you started (cli_...) finished a turn ...`), with its `Bouncer note digest`: act on it as on a note of the app ("Report shape"). A prompt that holds only `bouncer-watch: <n> notes wait`, with no digest: run `bouncer-sessions notes --take | bouncer-note` once, and act on that digest. A note waits while your turn runs, and comes when it ends.
- **Start on any turn.** Nothing limits a start here. On a Bartender's turn, `start` stays `start`; only the cap queues. The rules for Remote Control, side sessions and detached sessions do not apply.
- **Auto mode.** Each Bartender starts with `--permission-mode auto`, and Claude Code decides. Claude Code 2.1.337 gives no auto mode to a Haiku model other than `claude-haiku-5-5` (its model check: `o.includes("haiku")&&o!=="claude-haiku-5-5"`), to a model before `claude-opus-4-6`, or when the plan or the settings turn auto mode off. The Bartender then runs in manual mode: it asks in its pane before each action, and `get <id>` prints `"permissionMode": "default"` after its first turn end. `start`, `send` and `model` print `No auto mode: ...` for such a Haiku model: tell the user once, and give unattended work a model that has auto mode.
- **Permissions.** When Claude Code asks in its pane (a permission prompt, a question, a dialog at its start), no note comes: Herdr shows the Bartender as `blocked` (`get <id>`), and a `send` answers `queued: ... it waits at a dialog`. Tell the user to answer in the pane (`<TICKET>: open`). An API error (a rate limit, a login) ends the turn with a `BLOCKED` note that has the exact error in `RESULT`: settle it as any `BLOCKED`. `bouncer-preflight` has no `clear-allowed` check here, and no allow rule for a session tool is needed.
- **Herdr.** `fix herdr` from `bouncer-preflight`, or `Herdr does not answer` from a command: tell the user to start Herdr; start and send nothing until then. A Bartender whose pane is gone keeps its record: its next `send` starts its session again, with its context.
- **Worktree.** With no `worktree_cmd` option, `start` makes the worktree under `.claude/worktrees/` of the main checkout, at the default branch of `origin`. With the option, `start` runs that command, and an assignment to a cleared Bartender makes the worktree of its new ticket, where its new session starts. The closing chain takes the worktree and the branch from the Bartender's row (`cwd`, `branch`).
- **Cost.** Each Bartender is an interactive Claude Code session on the user's own plan, as yours is.
