<!-- On-demand part of SKILL.md (the bouncer skill). ${CLAUDE_SKILL_DIR} is the folder of SKILL.md; write its real path. Section names in quotes are sections of SKILL.md. -->
# Claude Code CLI
The workflow of SKILL.md holds as it is. Only the session tools differ: a Bartender is a record of `${CLAUDE_SKILL_DIR}/scripts/bouncer-sessions`, and each of its turns is one headless `claude -p` run in its worktree. Where SKILL.md or another reference names a tool of the Claude desktop app, run the command of this table. A lane Bouncer puts `BOUNCER_LANE=<lane>` before it, as for every script. A command that changes state goes alone in its message ("A state-changing call goes alone").

| Desktop tool | Command (`bouncer-sessions ...`) |
|---|---|
| `ToolSearch` for the session tools | None: skip it |
| `list_sessions {"linked": true}` | `list`. The `bartenders` part of `bouncer-start` is the same list, and gives the stale check its `--turn` values |
| `list_sessions`, then `bouncer-route` | `route <TICKET> <repo> [--type Skill\|Cleanup] [--cap <n>]`: one call that prints the `action` |
| `list_sessions` to find another Bouncer of your key | None: the `one-bouncer` line of `bouncer-preflight` says it |
| `get_session` | `get <id>`; `get self` for your own title |
| `start_session`, then the model, the effort and the title | `bouncer-assign <7 arguments> \| bouncer-sessions start --assigned`: one call. It makes the worktree and prints the session id (`cli_<8 hex>`). `title: none`: add `--title "<title>"` |
| "Reset and assign", step 4 | `bouncer-assign <7 arguments> \| bouncer-sessions send <id> --assigned`: one call for the model, the effort, the title and the brief |
| `send_message` | `printf '%s' "<text>" \| bouncer-sessions send <id>`. While that Bartender's turn runs, the message waits and is its next turn |
| `clear_session` | `clear <id>`. It is never refused for an idle Bartender, so `--drop` is not needed |
| `set_session_title` | `title <id> "<title>"`. Your own: `title self "<title>"`; `bouncer-start` sets it at start |
| `set_session_model`, `set_session_effort` | `model <id> <model id>`, `effort <id> <effort>` |
| `stop_session` | `stop <id>` |
| `archive_session` | `archive <id>` |
| `list_events` | `events <id>` prints the transcript path (final acceptance only) |
| `bouncer-session last <session id>` | The same call with the `cli_` id |
| `open_session_in` (`<TICKET>: open`) | `open <id>`: give the user the command that it prints (`cd <worktree> && claude --resume <id>`). The band copies it itself |
| `mcp__ccd_pr__bind_pr`, `mcp__ccd_pr__set_monitor` | None: the brief tells the Bartender to watch its PR inside its turn. Send it the PR URL as before |
| The turn-end question box (`wrap_up`) | None: ask every open question in your reply |

Deltas:
- **Turn-end notes.** The plugin wakes you when a Bartender's turn ends. Your prompt is then the note of each Bartender that ended a turn (`The session "<title>" you started (cli_...) finished a turn ...`), with its `Bouncer note digest`: act on it as on a note of the app ("Report shape"). A prompt that holds only `bouncer-watch: <n> notes wait`, with no digest: run `bouncer-sessions notes --take | bouncer-note` once, and act on that digest. A note waits while your turn runs, and comes when it ends.
- **Start on any turn.** Nothing limits a start here. On a Bartender's turn, `start` stays `start`; only the cap queues. The rules for Remote Control, side sessions and detached sessions do not apply.
- **Permissions.** A Bartender runs in auto mode and cannot answer a permission prompt. A refused action comes back as `BLOCKED` with the exact error in `RESULT`, and `get <id>` names the refused tools in `denied`: settle it as any `BLOCKED`. `bouncer-preflight` has no `clear-allowed` check here, and no allow rule for a session tool is needed.
- **Worktree.** With no `worktree_cmd` option, `start` makes the worktree under `.claude/worktrees/` of the main checkout, at the default branch of `origin`. With the option, `start` runs that command, and an assignment to a cleared Bartender makes the worktree of its new ticket. The closing chain takes the worktree and the branch from the Bartender's row (`cwd`, `branch`).
- **Cost.** Each Bartender turn is a Claude Code run on the user's own plan, as your turns are.
