# Bouncer plugin

Bouncer mode for the Code tab of the Claude desktop app, for the Claude Code CLI and for Pi. You talk to one session, the Bouncer. It routes ticket work to a Bartender: a linked Code session in its own worktree (in the CLI, an interactive Claude Code session in a Herdr pane), one ticket at a time. A Bartender runs bounded parts of its ticket in Barbacks (Agent subagents with worktree isolation). Rounds shows each Bartender as a subagent of its Bouncer ([spec 2.1](../../docs/spec.md#21-desktop-session-files-read-only)). The names are in [GLOSSARY.md](../../GLOSSARY.md#bouncer-mode-roles).

## Install

```
/plugin marketplace add HenryQW/rounds
/plugin install bouncer@rounds
```

Start a new session that you open yourself, then say "bouncer mode" or run `/bouncer:bouncer`.

## Claude Code CLI
The same plugin runs Bouncer mode in a Claude Code terminal session, with the same workflow: routing, the pool and its caps, the queue, the questions, the grants, the decisions, the ledger, the report shape, the closing chain, the titles and the band. Only the session tools differ, because the CLI has none of the app's session tools. Bartenders need [Herdr](https://herdr.dev): each one is an interactive Claude Code session in a Herdr pane.

1. Start Herdr. Start `claude` in the main checkout of the repo, then run `/bouncer:bouncer` (a lane Bouncer: `/bouncer:bouncer oncall`). `bouncer-start` prints `runtime: cli`, and the Bouncer then reads `references/cli.md`, which gives the command for each session tool.
2. A Bartender is a record in the plugin data folder (`<repo>/sessions/<id>.json`, with an id such as `cli_1a2b3c4d`). Its session is an interactive `claude --permission-mode auto` in a Herdr tab of its own, in its worktree, with the model and the effort that the Bouncer set. The tab is in the Herdr workspace that has the repo's name, and it takes no focus. `skills/bouncer/scripts/bouncer-sessions` has one command for each session tool of the app: `list`, `get`, `start`, `send`, `clear`, `stop`, `archive`, `title`, `model`, `effort`, `last`, `events` and `open`. It starts the session with `herdr agent start` and gives it each message with `herdr agent prompt`. A message to a Bartender whose turn runs waits and is its next turn. When the session cannot take it then (Herdr refuses the prompt, the session is gone, or you pressed Esc in the pane, which runs no Stop hook), the message still waits and the Bouncer gets a `BLOCKED` note. A new model or effort starts an idle session again in a new pane, with its context (`claude --resume`); the plugin types no command of Claude Code into a session, because `/model` asks in a dialog and writes the model to your `~/.claude/settings.json`. A new title goes to the record and to the Herdr tab and pane. Herdr counts its pane ids again after a restart, so a saved pane id can name another pane: with no live agent, `bouncer-sessions` closes or renames a pane only when Herdr shows it in the Bartender's worktree.
3. With the `worktree_cmd` and `worktree_path` options, `bouncer-sessions` makes each Bartender worktree with your command. Without them it runs `git worktree add` under `.claude/worktrees/` of the main checkout, at the default branch of `origin`.
4. When a Bartender's turn ends, the plugin's Stop hook in the Bartender's own session writes its report to `<repo>/notes.jsonl`, once a turn. A plugin monitor (`monitors/monitors.json`, which runs `bouncer-watch`) starts with the skill. It waits on that file with no model turn and wakes the Bouncer with one line for each batch of notes. The plugin turns that line into the app's note text with the `bouncer-note` digest: one prompt for all notes that wait. A note that comes while the Bouncer works goes when that turn ends.
5. To read or steer a Bartender yourself, click its pill or its card: Herdr shows its pane. When its pane is gone, the band copies `cd <worktree> && claude --resume <id>` instead. Your answers still go to the Bouncer.

Cost: each Bartender is a Claude Code session on the same Claude plan as the Bouncer. The plugin uses no other account. A Bartender's pane gets `CLAUDE_CONFIG_DIR`, so it keeps your login, and the variables of the Bouncer's session that select the provider and the gateway and hold no secret: `CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`, `CLAUDE_CODE_USE_FOUNDRY` and each `ANTHROPIC_*` such as `ANTHROPIC_BASE_URL` and the `ANTHROPIC_DEFAULT_*_MODEL` map. They go as arguments of `herdr`, which `ps` shows. So a key, a token or custom headers (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_CUSTOM_HEADERS`, `CLAUDE_CODE_OAUTH_TOKEN`, and any `ANTHROPIC_*` with `KEY`, `TOKEN`, `SECRET`, `PASSWORD`, `HEADER` or `CREDENTIAL` in its name) never goes to the pane: `bouncer-sessions` prints one line that names each one it did not pass. Set those, and the variables of your cloud provider (`AWS_*`, the Google ones), in your shell profile, so that a new pane has them.

Why not `claude -p`: a headless run draws the limits of a Claude plan faster than an interactive session (users report about 1.8 times, [anthropics/claude-code#107106](https://github.com/anthropics/claude-code/issues/107106)). No script of the plugin runs one ([decision log](../../docs/bouncer-mode/decisions.md), 2026-12-07).

Limits of the CLI:
- A Bartender that Claude Code asks (a permission prompt, a question, the trust dialog of a new folder) waits in its pane, and no note comes. Herdr shows it as blocked: answer it there. An API error ends the turn with a `BLOCKED` report that has the exact error.
- Claude Code decides auto mode at each start. Claude Code 2.1.337 gives none to a Haiku model other than `claude-haiku-5-5`, to a model before `claude-opus-4-6`, or when your plan or your settings turn it off. Such a Bartender runs in manual mode (the footer says "manual mode") and asks in its pane before each action. For such a Haiku model, `bouncer-sessions` says so at the start.
- Do not run `/clear` or `/resume` in a Bartender's pane: its notes stop, because the plugin knows the session by its Claude session id. Ask the Bouncer to reset the Bartender.
- A Bartender session loads the plugin as any session does, in its own worktree. Install the plugin at the user scope: a local or project install does not load there, so no note comes, and `bouncer-preflight` prints `fix plugin-scope` for it. With a plugin checkout (`--plugin-dir`, a local marketplace), `bouncer-sessions` starts each Bartender with `--plugin-dir` for that checkout.
- A Stop hook of another plugin, or of your settings, that blocks a Bartender's stop is not supported. The Bouncer gets the note at the first stop, while that hook keeps the Bartender at work. The later stop of that turn adds no second note.
- The `bouncer-watch` monitor also wakes the Bouncer, in the CLI and in the desktop app, when a check-back item comes due: a Bartender that waited 2 h on background work with no report, for example after a restart killed that work. It looks every 5 minutes.
- The monitor starts when the `bouncer` skill starts, and never in a headless session. After you restart the Bouncer session, run `/bouncer:bouncer` again. Without the monitor, a note goes to the Bouncer when its next turn ends.
- Nothing watches a PR for a Bartender: it runs `gh pr checks --watch` in the background and ends its turn; the exit wakes it.
- Rounds groups Bartenders under a Bouncer only for the Claude desktop app. It does not read the CLI records; a CLI Bartender is a Herdr agent to it.
- The scripts and the plugin find the runtime themselves: the app's host session id or its entrypoint name means `desktop`, and any other Claude Code session means `cli`. `BOUNCER_RUNTIME=cli` or `BOUNCER_RUNTIME=desktop` overrides it.

## Pi
The same folder is also a [Pi](https://pi.dev) package (`package.json`): Pi loads the same `skills/bouncer` and the extension `pi/extension.ts`, which does what the hooks and the monitor do in Claude Code. The workflow and the session commands are those of the CLI; `references/pi.md` lists what differs. [runtime-contract.md](runtime-contract.md) names what each runtime gives, and `scripts/tests/conformance.sh` checks it in all three.

1. Start Herdr. Start Pi with the package in the main checkout of the repo (`pi -e <this folder>`, or `pi install <this folder>`), then run `/skill:bouncer` with your request. `bouncer-start` prints `runtime: pi`.
2. Each Bartender is a Pi session in a Herdr pane of its own (`herdr agent start --kind pi`), with the model of the decision table as Pi names it (`claude-opus-5-5` is `opus-5.5`) and the effort as its thinking level. `BOUNCER_BARTENDER_KIND=claude` in the Bouncer's environment starts Claude Code Bartenders instead.
3. A Bartender's turn ends at Pi's `agent_before_settle` event: the extension gives `bouncer-report --stop` the Stop event of Claude Code, so a malformed report gets one correction and a turn end gives one note. The Bouncer's extension runs `bouncer-watch` and wakes the Bouncer once for each batch of notes, with the `bouncer-note` digest. No timer wakes the model.
4. Options: Pi reads `~/.pi/agent/config/bouncer.json`, `{"options": {"<name>": "<value>"}}`, and not the options of Claude Code, which name the setup of your Claude Code sessions. `pi_models` maps a model id of the decision table to a Pi model (`claude-opus-5-5=haiku-5.5; ...`).

The gate is on from `bouncer-start`, and it stays on in that chat after `/reload`, `/resume`, `/fork` or a restart. After `/reload`, and after a restart when the key is still this session's, the session also goes on as the Bouncer. When another Pi process has the same chat open and holds the key, that one keeps it. In the other cases (the key is free or another session holds it), run `bouncer-start` again to get the notes. A chat that an earlier version of the plugin started has the gate again after one `bouncer-start`.

Limits of Pi:
- Pi has no auto mode. In a Bartender the extension refuses `git push` and each `gh` call that writes; in the Bouncer it runs such a command with no question only when a grant names the action and the target of the command names the ticket; else you confirm the exact command. The target of a push is each branch that it names, the target of a PR command is the head branch of its PR (for `gh pr create`, the value of `--head`), and the target of a `gh issue` command is the number of its issue. A ticket key in a title, a body or a comment does not count. The gate asks when it cannot tell the target: a push with no branch, `gh pr create` with no `--head`, a PR command with no PR, arguments from `xargs`, or a PR number after a `cd` in the middle of the command, after `gh repo set-default` or with `GH_REPO`. No grant covers a force push, a branch delete (`gh pr merge --delete-branch` too), a push to `main` or `master`, a push of tags or of all branches, a `git push` option that the gate does not know, `gh pr merge --admin`, a delete, or a `gh` write outside a PR or an issue (a repo, a release, a workflow run, a secret, a label), and no grant covers a `gh api` write other than to an issue, a comment or a review, or any GraphQL write (`gh api graphql`), also with a "message" grant: you confirm each one. The gate reads the text of the command. It looks through shell words (`if`, `do`), wrappers (`timeout`, `xargs`), `bash -c`, `eval`, `ssh`, `parallel`, `flock`, `env -S`, substitutions and heredocs. It skips the text of a heredoc only when each command that gets the text is known to read text (`cat`, `git commit -F -`, `gh`), and nothing else in the call can run it (`bash`, `sudo`, `chmod`).
- The gate stops a mistake, not a hostile model. It does not see these: a script file that pushes, a Git, `gh` or shell alias, a command name in a variable (`$GIT push`), text that a pipe or a file gives a shell or `parallel` (`echo ... | bash`), a text argument that another program runs (`tmux send-keys 'git push'`), code of another language (`python3 -c`), a `gh` extension, and another tool that publishes or deploys (`npm publish`, `wrangler deploy`, `curl`). It also stops some calls that only read: each `gh api graphql` query, and `--help` or `--dry-run` of an outward command. A PR whose head branch does not name the ticket always asks. It reads each word as a possible command, so these words with no quotes stop too: `ls git push`, `pytest -k git push`. Put them in quotes. The same words in the heredoc text of a command that it does not know stop too, also in the middle of a sentence: write the text to a file in one call, and use the file in the next.
- After a restart of Pi, the next question of a ticket does not replace the open one: the plugin replaces only a line that it wrote in the same process. The note still comes with the new question, and the Bouncer changes the line itself (`bouncer-questions add`).
- A Pi Bartender has no background task that wakes it, so it waits for a Barback or CI inside its turn (the brief says so).
- An extension of yours that asks at start (a dialog) keeps the brief until you answer it in the pane, as a Claude Code dialog does.
- There is no band and no pane: `bouncer-sessions list` and `bouncer-questions list` show the pool and the questions.

## Configure

| Option | Default | What it does |
|---|---|---|
| `status_codes` | `Backlog=Bklog; Todo=Todo; In Progress=Dev; In Review=CR; In QA=QA; Done=Done; Canceled=Cxl; Duplicate=Dup; Open=Open; Closed=Done` | Maps each tracker status to the short code in a Bartender title, for example `🍸 [ABC-123] [Dev] Fix the login loop`. Use `Name=Code` pairs with `;` between them. |
| `records_dir` | blank | The folder of the ticket records, for example `~/.tickets`. Blank: `tickets/` in the plugin data folder. |
| `bartender_skill` | blank | A skill with your own routing and gates, for example post-merge checks and approvals. The Bouncer loads it, and each Bartender brief (Ticket, Skill, Cleanup) starts with a line to load it. |
| `worktree_cmd` | blank | A command that makes a worktree, run from the main checkout, with `{branch}` for the branch, for example `make worktree-add BRANCH={branch}`. When set, each Bartender makes its worktree with it and makes one the same way for each Barback, in place of `bartender-branch` and Agent worktree isolation. Set `worktree_path` too. |
| `worktree_path` | blank | The worktree that `worktree_cmd` makes, relative to the main checkout, with `{branch}`, for example `.worktrees/{branch}`. |
| `ticket_effort` | `medium` | The effort of a Code or Spike Ticket Bartender. |
| `brief_cmd` | blank | A shell command with `{ticket}` for the ticket key, for example `~/bin/ticket-brief {ticket}`. `bouncer-assign` runs it (20 seconds at most) and adds its output (at most 2,000 characters) to each Bartender brief under `Ticket context:`. A failure or a timeout: the brief goes without it, and `bouncer-assign` prints one warning line. |
| `lanes` | blank | Which tickets each lane Bouncer takes, as `<lane>=<rule>` pairs with `;` between them, for example `oncall=triage tickets; bbk=Linear project Bug Be Killed`. The Bouncer judges each ticket against the rules. A ticket is in one lane only. |

Set it with `/plugin configure bouncer@rounds`, then start a new session.

The plugin manifest defines the defaults. The title, assignment and ledger scripts use `bouncer_config.py` to read stored options and manifest defaults. The band gets its options from Claude Code.

Models for Barbacks and the place of decision records come from your own rules (`CLAUDE.md`).

## Questions and approvals
The Bouncer asks you only before an outward action (a message other people read, a push, PR or merge, a delete that cannot be undone, money or access) or when no rule or default covers a choice. Your own rules can add actions. It does reversible steps, such as starting a Bartender or a spike, with no question and reports them in one line.

- **One yes for each Bartender ticket.** At routing, the Bouncer asks once for the ticket's closing chain, for example `push, pr, merge`. A request that already says it ("fix it and merge") is the yes. The grant is a line in `grants.md`. The chain stops and asks again when a check fails, the scope changes, an action is outside the grant, or an approved text changed.
- **The Bouncer runs outward actions.** Bartenders only prepare them: a committed branch, and the PR text and comment drafts in the ticket record. Auto mode refuses an approval that one session relays to another, so the session where you said yes runs the push, the PR, the merge and the comment.
- **Decisions are kept.** The Bouncer records each of your decisions in `memory.md` (one short line) and in a domain file under `decisions/` (the decision and why). It reads the memory in each new session, and a domain file only when it needs the reason. When a request, a Bartender or a ticket conflicts with a recorded decision, it asks you to keep or replace that decision. It does not pick one itself. The plugin also attaches the memory to the first prompt of each Bouncer session, so a cleared or restarted Bouncer has it at once. The Bouncer closes a question only with the id of the decision that records your answer, or with `--none` for a one-off answer.
- **"What should I work on"** names only tickets that can be worked now, and lists the others with a one-line reason (blocked, waiting for a release or another ticket).
- If a hook rewrites Bash commands (rtk runs `git push` as `rtk git push`), an allow rule must name the rewritten form.

## Band
A Bouncer session shows a band above the prompt. The band is always one line: the Bartenders that fit, each one pill (its traffic-light dot (🔴 needs you, 🟡 a turn runs, ⚪ no turn runs but it still holds its ticket, 🟢 idle and free; the mapping is in the skill's "Band" section), its key, the status chip and the PR (linked to GitHub)), then `+N` for the rest. A click on a pill's dot and key opens that Bartender's session in split view. When the pills do not all fit, they drop their PR links first, so more of them show; at the right end `N waits on you` and `N to act` in red (each only above zero) and Open Pane. Open Pane, `+N` and `N to act` open the Bouncer pane beside the chat (or bring it to the front); where the pane cannot show yet, a toast says why. The pane, in Linear's design tokens (dark or light, as the system appearance; in the Claude Code CLI, the text colours of the Claude Code theme): a header row (**Bouncer**, the repo; on the right `Queue N`; each card shows its own dot), the numbered `Undecided N` list of open questions (a click opens that Bartender), the `N to act` list, then `Bartenders N` and one card a Bartender, two a row, all of equal width. In the Claude Code CLI the pane lists one Bartender a row instead (dot and session title, key, chip, time and `⋯`; under it the open PRs and the next step), each option of an undecided item has its own line, and each link is a button that opens its URL. Each active Bartender has a card. Row 1 is its dot and session title, such as `🟡 Fix the login loop`, one button that opens that Bartender's session, and `⋯`. Row 2 holds the facts in quiet text: `MIDI-123` linked to Linear, the status chip and `28m` at the right end. Row 3 has every open PR of the ticket, each linked to GitHub in its state colour with its base while open (`⑂ #17860 → dev  ⑂ #17863 → staging`). Row 4 is the ledger's next step (never a merged or closed PR's), or the last RESULT or wait reason, else nothing. All idle ones share one `🟢 N idle` card; every Bartender has a card. A click on a card's dot and session title opens that Bartender's session in split view (the key stays the Linear link). A click on a card's `⋯` shows Status, Stop and Reset on one row under its next step, as three buttons of equal width; Reset is red, and Stop and Reset send only after a second click on `Confirm Stop?` or `Confirm Reset?` (Cancel, or 5 seconds with no click, goes back). The band appears once the session loads the `bouncer` skill or sets a Bouncer title, and only in that session. It learns the pool from the Bouncer's linked sessions (`list_sessions`: titles, last activity, PRs, whether a turn runs) and from the Bouncer's own `start_session`, `set_session_title` and `archive_session` calls. It reads the queue, the questions and the ledger again at session start and after each of the Bouncer's turns. `N to act` counts only the ledger items that are due (`bouncer-ledger due`, run once a turn); a click lists each one under the header as its key (a link to the PR or the Linear issue), its next step and Ask Bouncer. An open item that is not due shows only as its card's next step.

The band also lets you act:
- In the pane, a click on a card's `⋯` opens its menu: Status, Stop and Reset send the Bouncer a prompt such as `ABC-123: stop` (Stop and Reset after `Confirm Stop?` or `Confirm Reset?`). On the idle card, each session has its own menu row, each action names one session (`Reset 01585d74`) and the prompt names its session id (`local_…: reset`). The band never talks to a Bartender.
- With the `linear_workspace_url` plugin option set (for example `https://linear.app/<workspace>`), a ticket key is a link to its Linear issue.
- The band sends one prompt at a time: none while a question waits on you or while the Bouncer works. Open still works then.
- When the number of questions that wait on you goes up, you get a notification. The plugin sets the `!` and the count itself from `questions.md`, and each Bartender's status code from its turn-end report.
- The pane's `N to act` list shows the ledger items that are due (`bouncer-ledger due`), one row each: the key, linked to the PR or the Linear issue, its next step and Ask Bouncer. Open items that are not due show as their card's next step.
- The pane's `Undecided N` list shows every open question (the lines of `questions.md` in the plugin data folder), oldest first, numbered, with its options under it (`yes · no` when it has none) and the pick marked. Long text wraps; it is never cut. Answer several in one reply, one `<n>. <answer>` line each (`1. yes`, `2. B`); the Bouncer acts on each answered item and keeps the others open. A number stays the same until an item above it is answered. The head row has Pick and Default buttons: a click sends that answer to the Bouncer, as if you typed it. A click on a row opens that Bartender's conversation in split view beside the Bouncer; if the app refuses, the band asks the Bouncer to open it. You still answer the Bouncer. When a Bartender ends a turn with `NEEDS_INPUT`, the plugin adds its question to the list at once.
- In the pane, click `Queue N` to list the queued tickets, one line each (`KEY · repo · mode`). Pop and Remove send the Bouncer `queue: pop` or `queue: remove ABC-123`; the Bouncer runs `bouncer-queue`.

- One Bouncer a key: a Bouncer runs in a repo's main checkout and routes only that repo; Bouncers of other repos run beside it. Its title is `🚪 Bouncer <repo>`. The first Bouncer of a repo claims `<repo>/bouncer` in the plugin data folder and frees it when its session ends. The band of a second Bouncer of the same key shows only "another session is the Bouncer of <key>" and Take Over.
- Lanes: several Bouncers can share one repo, one for each lane. Start each one in the repo's main checkout with its lane as the skill argument, for example `/bouncer:bouncer oncall` and `/bouncer:bouncer bbk`. A lane is lowercase letters, digits and `-`. The key of a lane Bouncer is `<repo>:<lane>`, its title is `🚪 Bouncer <repo> <lane>`, and it claims `<repo>/<lane>/bouncer`. Each lane has its own queue, questions, band and caps; grants, decisions, the ledger and the ticket records stay shared. A Bouncer lists, titles and counts only the Bartenders that it started. The `lanes` option says which tickets each lane takes; a lane Bouncer that gets a ticket of another lane names the Bouncer that owns it. With no lane, a Bouncer works as before.

## Data
The plugin keeps its state in the data folder that Claude Code gives it: `~/.claude/plugins/data/bouncer-rounds/` (`bouncer-inline` for a `--plugin-dir` checkout). `skills/bouncer/scripts/bouncer-data` prints the path.

| File | Holds |
|---|---|
| `<repo>/queue.md` | One Bouncer's tickets above the Bartender cap, one line each (a lane Bouncer: `<repo>/<lane>/queue.md`) |
| `<repo>/questions.md` | One Bouncer's questions that wait on you, one line each, oldest first (a lane Bouncer: `<repo>/<lane>/questions.md`) |
| `grants.md` | Your one yes for each ticket's closing chain, one line each |
| `memory.md` | The decision memory, read whole in each new session: one short line a decision (`D<n> \| date \| scope \| domain \| decision`). The Bouncer adds each decision of yours and each default that a later session must follow, and asks you when new information conflicts with a decision. The decisions in force have a cap of 8000 characters, so the whole list fits in context; a replaced decision stays as history, marked `superseded by`, and does not count |
| `decisions/<domain>.md` | One record a decision of that domain: the decision, why, and the source (your words or the default's reason). Read only on demand |
| `decisions/INDEX.md` | The router: one line a domain, with what it covers, its active count and its file, so the Bouncer opens only the domain it needs |
| `decision-table.md` | Rows that the Bouncer adds to its decision table when you answer a question that no row covered |
| `<repo>/sessions/<id>.json` | Claude Code CLI only: one Bartender each (its title, model, effort, worktree, Claude session id and last answer), with its lock and its log. A lane Bouncer: `<repo>/<lane>/sessions/` |
| `<repo>/notes.jsonl` | Claude Code CLI only: the turn-end notes that the Bouncer did not get yet, one line each |
| `<repo>/self.json`, `<repo>/bouncer.pid` | Claude Code CLI and Pi: the Bouncer's own title, and the process that holds the key |
| `tickets/<TICKET>.md` | Ticket records, unless the `records_dir` option names another folder. Each record's `LEDGER` section holds its work to revisit (an open PR, a held message, a follow-up, a staging check); `bouncer-ledger due` lists what is due |

Each command matches the ticket key as literal text. Queue and grant replacements go to the end of their lists. A replacement question keeps its position. If an older file has multiple grants for one ticket, the plugin requires a new grant or removal of the saved grants.

The pool is in the session titles, so it needs no file. Every Bouncer sees the same folder; the queue and the questions are per key, in `<repo>/` or `<repo>/<lane>/`. The first run of 0.10.4 moves an older `queue.md` and `questions.md` into the first Bouncer's repo folder, once. Plugin updates keep the folder. `claude plugin uninstall bouncer@rounds` deletes it unless you add `--keep-data`.

## Token use
Each model call of the Bouncer reads its whole context again, so a call costs more than the text it writes. The plugin does in a script each step that needs no judgment, and one script covers one event:

| Event | One call | It prints |
|---|---|---|
| Bouncer start, and after a clear | `bouncer-start` | The preflight checks, the decisions, the due and stale ledger items, the questions, the queue and the grants |
| Before an assigned Bartender ends its turn | `bouncer-report --stop` | One correction request, with every error and its limit, if the report has the wrong fields, ticket, status or length (480 characters). A turn with no report, or `WORKING`, ends with none while the Bartender's background work runs (`bouncer-session live`): its task notification wakes the Bartender, and the Bouncer gets no note for it. Such a turn sets the check-back item `<TICKET>:waiting` (due 2 h later) in the ticket record, and the next report clears it |
| A Bash call of an assigned Bartender | `wait-guard` (PreToolUse) | A refusal of a foreground wait loop (`while`, `until` or `for` with a sleep, or a loop on a `tasks/*.output` file): end the turn, or run the wait in the background |
| A Bartender's turn-end note | `bouncer-note` | The report (from the Bartender's last answer when the note's 400 characters lost it), or `report: waiting` for a Bartender that waits on its background work, the acceptance check, the grant, the record's drafts and open ledger items |
| An assignment | `bouncer-assign` | The title, the model, the effort and the filled brief, with the `brief_cmd` output |

In the Claude Code CLI, one call also covers a route (`bouncer-sessions route`), a start (`bouncer-assign ... | bouncer-sessions start --assigned`) and a reset with its assignment (`bouncer-assign ... | bouncer-sessions send <id> --assigned`), so the Bouncer copies no brief and no session row.

The plugin hook runs `bouncer-note` on a turn-end note and attaches the result to the prompt, so the Bouncer spends no call on it. It drops a note whose every Bartender waits on its background work or sent an empty `BLOCKED` report: that note starts no Bouncer turn. In the same way it attaches the due ledger items when they change. It never asks the Bouncer to clear itself: auto-compaction handles the Bouncer's context size.

## Known limits

The first four limits are for the Claude desktop app. The limits of the CLI are in "Claude Code CLI".

- The Bouncer must be a session that you open, in the main checkout of the repo it routes. Do not move it with `change_directory`: hook paths stay on the old folder and Bash breaks. `bouncer-preflight` checks the folder, the hook paths, the plugin version and the `clear_session` allow rule. With Remote Control on, a session that another session started cannot start Bartenders. A request for another repo goes to that repo's Bouncer.
- Never detach a Bartender: its reports then do not reach the Bouncer.
- `bouncer-session` reads the Claude desktop app's session files (`~/Library/Application Support/Claude/claude-code-sessions`, macOS) and the transcripts in `~/.claude/projects`. If the app changes them, `bouncer-note` prints `report: none` for a note that lost its report, and the Bouncer checks the evidence itself.
- Outside `bypassPermissions` mode, the app asks you before each Bartender reset (`clear_session`) and before a model or effort above the Bouncer's own.

## Develop and test

1. Add your checkout as a local marketplace and install from it. Claude Code then reads the plugin from your folder, so edits apply with no copy and no version change:
   ```
   claude plugin marketplace add <path to your Rounds checkout>
   claude plugin install bouncer@rounds
   ```
2. After each change, run the fixture test and the validator from the checkout. The test needs `python3`, `jq` and `git`. It uses no network.
   ```
   bash plugins/bouncer/skills/bouncer/scripts/tests/bouncer.sh
   claude plugin test plugins/bouncer
   claude plugin validate plugins/bouncer
   bash plugins/bouncer/skills/bouncer/scripts/tests/conformance.sh
   ```
   `conformance.sh` checks the runtime contract in the desktop app, the CLI and Pi (it needs Node 23.6 or later), and `conformance-faults.sh` checks that a planted fault in each behaviour makes it fail (about 7 minutes).
   The evals in `evals/` run the Bouncer skill on a model, so they cost money and are not part of CI. Run them after a change to how the Bouncer answers questions:
   ```
   claude plugin eval plugins/bouncer --scaffold --allow-tools Bash --ablation none --model sonnet --no-publish
   ```
3. Open a new session to try a change to `SKILL.md` or `references/`. The Bouncer reads a file in `references/` only when the router table in `SKILL.md` names its trigger. A running session keeps the skill text that it loaded first. A script change applies at once.
4. For a full run, open the Bouncer session yourself and point it at a test repo, so that the Bartender branches go there. Start it with `/bouncer:bouncer`, so that no other skill with Bouncer text answers instead.
5. To test the option, set it, then open a new session:
   ```
   echo '{"status_codes":"Todo=Todo; Doing=Dev"}' | claude plugin configure bouncer@rounds --values-stdin
   ```
   While the option is unset, Claude Code shows `${user_config.status_codes}` as plain text in the skill, so `bouncer-title` reads the default from `.claude-plugin/plugin.json`.
6. To try the Claude Code CLI runtime, start Herdr and use a test repo, as each Bartender is a real Claude Code session:
   ```
   cd <main checkout of a test repo> && claude
   /bouncer:bouncer
   ```
   Check that `bouncer-start` printed `runtime: cli`, that `/tasks` lists the monitor "Bouncer: turn-end notes of the Bartenders", and that a routed ticket starts a Bartender (`bouncer-sessions list`). When its turn ends, the Bouncer must start a turn by itself with the note and its digest. `claude --debug` logs each `prompt.submit` hook result. Without a model call, `BOUNCER_HERDR_BIN=<a fake herdr>` stands in for Herdr, as the fixture test does: it records each call, and the test runs the plugin's Stop command for each turn end.
7. To remove the local install:
   ```
   claude plugin uninstall bouncer@rounds
   claude plugin marketplace remove rounds
   ```
