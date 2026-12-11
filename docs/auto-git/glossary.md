# Auto Git

Approves teammates' PRs, merges my own when they are ready, and lists my open PRs.

## Passes

**Pass**:
One run of the functions that are on: one GitHub query, then the approvals and merges it allows, each written to the record and the log.
_Avoid_: job, run

**Function**:
Auto approve or auto merge; each has its own section in config.json and its own Settings page, with an enabled switch.

**Started / Stopped**:
Started means passes run every interval while the app is open; Stopped means no pass runs.
_Avoid_: running, loaded

**Dry run**:
A pass with no writes; functions that are off run too. The Dry Run page says so in the section header ("Auto approve is off"); `AutoGit --dry-run` marks their lines "[function off]".

**Record**:
The SQLite file of passes, their actions, the user's PRs, the PR events and the merged PRs (ADR 0002). The app is its only writer.
_Avoid_: database, cache, history

**Auto Git window**:
The one window of the app: a sidebar with My PRs, Dry Run, Activity, Merged and Settings (D15).
_Avoid_: main window, Settings window

**Activity**:
The page that lists the passes in the record and their actions. It replaces Open Log.
_Avoid_: history, log

**Ready to merge**:
Every merge condition holds: not a draft, base in the merge bases, CI green, review decision APPROVED, merge state CLEAN, no unresolved review thread, the required label if one is set.

**Notice**:
The one summary notification of a fetch or a pass ("2 PRs changed"), NTF-1.
_Avoid_: alert, banner

**Needs you**:
A PR that cannot merge and whose first reason is red or orange (LST-4): the user acts next. A My PRs section and the cause of the orange dot on the menu bar icon (D32).
_Avoid_: urgent, blocked

**Waiting on others**:
A PR that cannot merge and whose first reason is blue or grey: GitHub or a reviewer acts next (D32).
_Avoid_: waiting, pending

**Part week**:
A week of the Merged chart that the range covers for fewer than 7 days: the first or the current week (D32).

## PRs

**My PRs**:
The user's own open PRs, from `gh` (author `@me`).

**Merged**:
The page that shows how many PRs the user merged, per week and per repo, in a range (D22). Its merges come from GitHub search, not only from the merge function.

**PR event**:
One change of a stored PR: state, CI, approvals, merge state, draft or head commit.

**Left**:
The state of a stored PR that is no longer open and that the app did not merge (merged or closed elsewhere).

**Approvals**:
The number of distinct reviewers whose latest review is an approval.

**Linear key**:
A Linear issue identifier such as `ABC-3226`, found in a PR's title, branch or body.

**CI state**:
Passing, failing, pending or none, from GitHub's check rollup state; both functions read it (SUCCESS counts SKIPPED and NEUTRAL checks as green).

Rules: one term per concept; the UI, the code and the docs use the same word; add a term when a new concept appears, in the same commit.
