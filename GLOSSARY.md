# Rounds

Live state of AI coding sessions on one Mac, from several agents, in one list behind a screen-edge pill. The name is a round of drinks; the four tile names carry the drinks pun.

## Sessions and agents

**Session**:
One unit of agent work the user can open and continue: a Claude Code session, a Codex thread, a pi session, a herdr agent pane or an Orca bot chat.
_Avoid_: task, activity, conversation, convo, job

**Agent**:
The tool that runs a session and reports its state: Claude Code, Codex, pi, herdr (for the agents in its panes: pi, Claude, droid) or Orca (for the user's chats with its bots). A pi session that runs in herdr shows once, from herdr.
_Avoid_: source, origin, provider, platform

**On** / **Off**:
Whether an agent can report live state. Claude Code and Codex are on while their hooks are installed; pi while its extension is installed; herdr while it is running; Orca while its switch is on. The window shows only the sessions of agents that are on.
_Avoid_: enabled, connected, disabled

**Thread**:
Codex's word for a session; used only when the text is about Codex.

**Orca server**:
Another Mac that the user paired with Orca on this Mac. The chats and Items of its bots show in Rounds with its name.
_Avoid_: host, environment, remote

**Orca Item**:
A note of an Orca bot, often with a question to the user. While it is in Orca's Needs You list, its chat is Needs input.
_Avoid_: task, ticket, notice

**Child session**:
A session that another session (its parent) started: a fork, a side session or a subagent. It shows under its parent while the parent is listed, else on its own. A Bartender and an Orca worker show only under their parent.
_Avoid_: subsession, nested session

**Context row**:
Under a status tile, a parent session that is not in that tile, shown grey and without a dot above its children that are. It only shows where the children belong: it cannot be selected, and its chevron folds it.
_Avoid_: ghost row, placeholder parent

**Subagent**:
A child session that another session started to do part of its work. It never makes the pill alert: the session that started it handles its result and asks the user itself. A running worker of an Orca bot chat is a subagent of that chat, until an Orca Item of the worker needs the user.
_Avoid_: worker (except for the Orca chat that a bot chat starts)

**Fork**:
A child session that the user made from another session.
_Avoid_: copy, branch

**Direct**:
A child session that works in its parent's folder.
_Avoid_: inline, shared

**Isolated**:
A child session that works in a folder of its own. The kind comes from the folder, not from how the child started.
_Avoid_: sandboxed, separate

**Background task**:
Work a session left running after its turn, such as a shell command or a subagent inside a Claude session.
_Avoid_: job, child

**Ticket**:
A Linear issue or a GitHub issue linked to a session: by its branch, its pull requests or its first prompt. A row shows it in a grey mark under the time.
_Avoid_: issue (alone), task, card

**Channel**:
A remote service that gets push messages from Rounds: Telegram or Bark. A channel sends only after the user gives its values (a token, a key).
_Avoid_: provider, integration, sink

**Project**:
The repository a session belongs to; worktrees join their repository.
_Avoid_: repo, workspace, folder

## Bouncer mode roles

Bouncer mode runs as the `bouncer` plugin (`plugins/bouncer`) in Claude desktop and in the Claude Code CLI, and as a Pi package from the same folder. Rounds reads the session titles of Claude desktop (spec 2.1). The first Pi Bouncer, a loop over GitHub issues, was dropped on 2026-12-07; its design stays for reference ([docs/bouncer-mode/pi-loop.md](docs/bouncer-mode/pi-loop.md)), and Claim, Wake and Orphan are its words.

**Bouncer**:
The user-facing agent that assigns repository tasks to Bartenders and coordinates their results. It makes routine decisions and decides which results need the user's attention.
_Avoid_: router agent

**Bartender**:
An agent that carries out a repository task in its own worktree on its own branch and reports to the Bouncer. Rounds shows a Claude desktop Bartender as a subagent of its Bouncer. One repository can have multiple Bartenders in separate worktrees. A Bartender can delegate bounded work to Barbacks.
_Avoid_: repository agent, network server

**Barback**:
A subagent that carries out bounded work for a Bartender and reports to that Bartender. It cannot delegate further or request input directly from the user. Rounds counts the Barbacks of working Bartenders on the folded Bouncer row.
_Avoid_: worker, runner

**Claim**:
The Pi Bouncer's mark on a GitHub issue that says one Bartender has it: the `bouncer:claimed` label. One issue has one claim.
_Avoid_: lease, lock, assignment

**Wake**:
A turn that the Pi Bouncer starts by itself because the state of its issues or Bartenders changed.
_Avoid_: tick, poll, nudge

**Orphan**:
A claimed issue that has a worktree or branch but no live Bartender. The Pi Bouncer reports it and does not start it again.
_Avoid_: interrupted, stale task

## States

**State**:
What a session is doing now, as one of the standard states below; every agent maps into them, whatever its own words.
_Avoid_: status (alone), label

**Detail**:
The agent's own words next to the state: a tool name, the permission asked for, "review", "Wakes in 5 min".
_Avoid_: sub-label, reason

**Needs input**:
The session is blocked until the user answers a permission, a question, a plan or an input request.
_Avoid_: blocked, waiting, attention required

**Failed**:
The last turn ended in an error.
_Avoid_: error, crashed

**Working**:
The session is in a turn now.
_Avoid_: thinking, busy

**Background**:
The session is between turns but still has work scheduled: background tasks, a subagent at work or a timed wake-up.
_Avoid_: waiting, scheduled

**Ready**:
The session finished a turn with a result the user has not looked at yet.
_Avoid_: done, review ready, unread

**Finished**:
The session finished and has nothing new for the user.
_Avoid_: idle, completed, done

**Stopped**:
The user interrupted the last turn.
_Avoid_: aborted, cancelled, interrupted

**Offline**:
The live state is unknown: the agent app is not running, or the session runs on another machine.
_Avoid_: stale, unknown

**Seen**:
A session the user opened in Rounds since its current state began. A Claude session is also seen when the user opened it in Claude, and a result of an Orca bot chat when the user read it in Orca. A seen result leaves Last Call; a seen wait stays in Last Call, but the pill no longer rings for it.
_Avoid_: read, clicked, acknowledged

## Groups and tiles

**Group**:
The place of a state in the list and the filters. Each group has a plain name, used in text, and a tile name, shown on its filter tile.
_Avoid_: category, bucket, queue

**Your Turn** (tile name **Last Call**):
The group of sessions that need the user, in one of five states (Needs input, Failed, Ready, Finished, Stopped): every wait (Needs input, Failed) until the agent goes on, and every result (Ready, Finished, Stopped) until the user opens it. A result of an Orca bot chat is never in this group. The pill shows its count.
_Avoid_: Need input, attention required

**Running** (tile name **On Tap**):
The group of sessions at work: Working and Background.
_Avoid_: active, busy

**Quiet** (tile name **Served**):
The group of sessions with nothing to do now: opened results (Ready, Finished, Stopped), every result of an Orca bot chat, and Offline.
_Avoid_: idle, done

**Older** (tile name **Aged**):
Sessions with no activity for the Aged time (1 day by default) that do not run or wait; shown only in a search or under their tile.
_Avoid_: archived, stale

**Another Round?**:
The empty Last Call list while no session is in Your Turn, with one button per agent that is on; a click on a button starts a new session there.
_Avoid_: all clear, empty state

## The user's marks

**Mark as Done**:
The user's note that a session needs nothing; the session leaves the list until it has newer activity.
_Avoid_: archive, dismiss

**Starred**:
A session the user starred in Claude or in Rounds; it shows at the top of the list, under a status filter only when it is in that group.
_Avoid_: pinned, flagged, favourite

**Hidden**:
A session the user took out of the list until they unhide it; it shows only in a search. A hidden AI account is a different thing (see AI quota).
_Avoid_: muted, archived

## Live state

**Hook**:
A command that Claude Code or Codex runs at each turn event, so Rounds learns state the app keeps only in memory.

**Hook state**:
The last turn events Rounds recorded for one session from its hooks.

**Rollout**:
Codex's record of everything that happened in a thread.
_Avoid_: transcript (that is Claude's record)

**Transcript**:
Claude Code's record of a session's messages.

## Window

**Pill**:
The tab at a screen edge that shows the counts and opens the session window. It shows the Your Turn count, pull requests that need the user included: red while a session in it failed or a notice did not reach the bot, orange while a session needs input or a pull request needs the user, and green while it holds only results (Ready, Finished, Stopped); with nothing in Your Turn it turns blue with the running count while sessions run. It rings (peeks out) only while a wait is not yet seen.
_Avoid_: handle, badge, edge tab

**Keep Awake**:
The feature that stops the idle sleep of the Mac and its displays: until the user stops it, for a time, or while a selected app runs. A cup on the pill shows that it is on.
_Avoid_: caffeinate, no-sleep mode

**Hold**:
One request to macOS to stay awake, with its reason. Each feature has its own hold; the Mac can sleep when no hold is on.
_Avoid_: lock, assertion (the macOS word)

**Dark Screens**:
The feature that keeps the displays of this Mac black for people near it, while the remote view stays normal and the Mac stays unlocked. An eye with a slash on the pill shows that it is on.
_Avoid_: privacy screen, curtain, blackout, lock

**Session window**:
The window that slides out from the pill's edge with the filter bar and the list.
_Avoid_: drawer, panel, popover

**Rounds window**:
The one main window of the app, with one sidebar for every page. The sidebar has a row for each subject: Pull Requests (only while Automation is on), AI Agents, Automation, Notifications, Tickets, This Mac and General. Its title is the name of the row (D69).
_Avoid_: Settings window, Pull Requests window, Rounds Settings, House Rules window (the two windows until D69, and their names), main window

**Tab**:
One page of a sidebar row that has more than one, in the control at the top of the window, in the toolbar. Its name has the state of its switch, if it has one: "Auto Merge: On".
_Avoid_: section, subpage

**List page**:
My PRs, Activity or Merged. It shows only while Automation is on.

**Settings page**:
Each other page of the Rounds window: the pages of AI Agents other than AI Quota, Automation, Notifications, Tickets, This Mac and General. "Settings" in a text means these pages. Settings… opens the last one that showed.
_Avoid_: preferences

**Filter bar**:
The tiles and agent toggles above the list.

**Tile**:
The filter for one group: a symbol, a count and the group's tile name.
_Avoid_: status tile, segment, chip

**Agent toggle**:
A filter that shows or hides all sessions of one agent.

**Rounds blue**:
The app's own colour: the icon, the running pill and the Another Round? banner.
_Avoid_: brand blue, accent (that is the system's selection colour)

## AI quota

**Limit**:
One allowance of an AI account in magpie, such as "5 hours" or "7 days", with what is left and when it resets.
_Avoid_: window (that is a window of the app), quota (alone), meter

**Deciding limit**:
A limit that stops the account when it is used up. A limit of one model only, or of extra credits, is not one.
_Avoid_: main limit, blocking limit

**Hidden account**:
An AI account the user took off the AI Quota page of this Mac until they unhide it. magpie still uses it. An account that magpie does not use is Off in magpie.
_Avoid_: disabled, removed, off

**Low**:
The state of an account with a deciding limit under 20% left, or at 0 while the account goes on with credits.
_Avoid_: almost empty, warning

**Not read since the reset**:
A limit that started again after its last reading, so what is left is not known. Short: unread.
_Avoid_: stale, 100% left

**Refresh**:
What the user starts on the AI Quota page to make magpie ask the AI providers again, for all accounts, one service or one account. A read is a different thing: Rounds gets the last values of magpie, by itself, and no AI provider is asked.
_Avoid_: reload, sync, update (that is a new version of the app)

**Read-only key**:
The magpie key that Rounds reads the quota with. It can change nothing and use no AI model.
_Avoid_: API key, main key

**Refresh key**:
The optional second magpie key, which Rounds uses only for a refresh and to test it. Without it, Refresh is off.
_Avoid_: write key, admin key

## Automation

Approves teammates' PRs, merges my own when they are ready, and lists my open PRs.

**Automation**:
The part of Rounds that approves and merges pull requests by the user's rules. A top-level name, as Last Call is; the plain words beside it are "pull request rules". It names the feature: its row in the sidebar and its state in the toolbar of the Rounds window, its switch and the status row (D88). In a text about a PR, Rounds is the one that acts: "Rounds merges it".
_Avoid_: House Rules (its name until 2027-01-01, which the saved keys, the command line and the website of the last release keep), Auto Git (its first name, which the code and its files keep), auto-git, PR bot

**Schedule**:
The last tab of Automation: the switch that turns it on, and the time between passes. Auto Review, Auto Merge and Workflow are the other three.
_Avoid_: General

## Automation: Passes

**Pass**:
One run of the rules that are on: one GitHub query, then the approvals and merges it allows, each written to the record and the log.
_Avoid_: job, run

**Rule**:
Auto Review or Auto Merge, the two rules of Automation; each has its own section in the rules (the Rounds setting `houseRules`) and its own Settings page, with an enabled switch. The two names have capitals and no hyphen in every text the user sees.
_Avoid_: function (the code comments and the older decisions use it), auto-merge, Auto Approve (the old name of Auto Review)

**Step**:
One part of a rule on its Settings page. Auto Review has five: Who, Where, Skip if, Only if and Then. Auto Merge has four: Who, Where, Only if and Then. The Workflow page has two: When and Tell. The Notifications page of Rounds has three: When, At once and Away. A step has its settings and the **outcomes** of the PRs that it stops: Not looked at, Skipped, Waits, Needs you, Failed, No notice, Not sent, No sound, No message (SET-10, SET-14, SET-15).
_Avoid_: diagram, pipeline, flow chart (the older decisions use it)

**Started / Stopped**:
Started means passes run every interval while the app is open; Stopped means no pass runs. The state shows as "Running" or "Stopped" with one Start or Stop button, in the status row of the session window and the toolbar of the Rounds window. "Pass Failed" means started, and the last pass had an error. Start asks first and says what the first pass does.
_Avoid_: running, loaded

**Dry run**:
A pass with no writes; rules that are off run too. It is the first section of Activity, which says so at the line of such a rule ("Auto Review is off"); `Rounds --house-rules-dry-run` marks their lines "[rule off]". Dry Run, with capitals, is the command that runs one.
_Avoid_: Dry Run page (it is gone, D55)

**Record**:
The SQLite file of passes, their actions, the user's PRs, the PR events and the merged PRs (ADR 0002). The app is its only writer.
_Avoid_: database, cache, history

**Activity**:
The page that shows what the passes of the last 7 days did, by day, with what failed and what waits first. Its first section is the dry run of this launch. It replaces Open Log.
_Avoid_: history, log

**Visit**:
One look at Activity, from when the page opens until it closes; a return within 10 minutes goes on with it. What came after the last visit is new.
_Avoid_: session, last read

**Ready to merge**:
Every merge condition holds: not a draft, base in the merge bases, CI green, review decision APPROVED, merge state CLEAN, no unresolved review thread (an outdated thread does not count), the required label if one is set, the label of the base if `merge.branches` gives one.

**Notice**:
The one summary notification of a fetch or a pass ("2 PRs changed"), NTF-1.
_Avoid_: alert, banner

**Event command**:
The local program that Automation runs, with no shell, when it merges a PR, when an open PR of the user has a merge conflict or failing CI or is blocked from Auto Merge, when a merge fails and when the Reviewer is to review a PR: one run for each change of state, with the JSON payload on stdin (EVT, D56). It is not a Notice: a Notice is a macOS notification on this Mac, and the event command lets another tool tell the user.
_Avoid_: webhook, hook (the Rounds hook is another thing), notification

**Workflow**:
The Settings page of Automation that shows which events give a notice, and edits the routes of the event command to Orca bots: one line for each owner, with its bot, its events and the status of its last notice (SET-10, D61, D80).
_Avoid_: Integrations, Orca page

**Bot not told**:
An event notice with no more tries (5 failed tries): a failure row of Last Call until Send Again, a later send that works, or Dismiss (ATT-5).
_Avoid_: lost notice, dead letter

**Route**:
One entry of `events.routes`: the PRs of an owner (or of one repo and base) and the recipient, an Orca bot, that gets their notices. It can be off, and it sends only the kinds in its list (EVT-3).
_Avoid_: rule (Auto Review and Auto Merge are the rules), subscription

**Reviewer**:
The Orca bot that Auto Review asks to review a teammate's PR in place of the approval: one time for each head commit and base, and one time for each review request that counts (`approve.reviewer`, SET-11, EVT-9). With an empty value, Auto Review approves. With `bot:`, no bot is picked, and Auto Review approves nothing and asks nobody.
_Avoid_: approver (a login that approved a PR), previewer (only the marker in the review body)

**Review request**:
A request on GitHub that names the user as a reviewer of a teammate's PR; a request to a team is not one. For an author on request (the field On request, `approve.request_authors`), each one starts one review by the Reviewer, unless a rule stops it (EVT-9, D72).
_Avoid_: ask, ping

**Needs you**:
A PR that cannot merge and whose first reason is red or orange (LST-4): the user acts next. A My PRs section, and the PRs that are rows of Last Call in the session window (D32, D51).
_Avoid_: urgent, blocked

**Waiting on others**:
A PR that cannot merge and whose first reason is yellow or grey: GitHub or a reviewer acts next (D32).
_Avoid_: waiting, pending

**Part week**:
A week of the Merged chart that the range covers for fewer than 7 days: the first or the current week (D32).

## Automation: PRs

**My PRs**:
The user's own open PRs, from `gh` (author `@me`).

**Merged**:
The page that shows how many PRs the user merged, per week and per repo, in a range (D22). Its merges come from GitHub search, not only from Auto Merge.

**PR event**:
One change of a stored PR: state, CI, approvals, merge state, draft or head commit.

**Left**:
The state of a stored PR that is no longer open and that the app did not merge (merged or closed elsewhere).

**Approvals**:
The number of distinct reviewers whose latest review is an approval.

**Linear key**:
A Linear issue identifier such as `ABC-3226`, found in a PR's title, branch or body.

**CI state**:
Passing, failing, pending or none, from GitHub's check rollup state; both rules read it (SUCCESS counts SKIPPED and NEUTRAL checks as green).

Rules: one term per concept; the UI, the code and the docs use the same word; add a term when a new concept appears, in the same commit.
