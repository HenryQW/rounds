# Plan: data store v2 (ADR 0002, D12)

Goal: one SQLite store that holds passes, actions, the user's PRs and PR changes, so that later features (notifications, Activity window, update branch, staging tracker, CI rerun, agent status JSON) read and write it with no new file. Delete this plan when done.

**Done:** File rules, Schema, Store API and Callers (`ActionStore.swift`, tests in `ActionStoreTests.swift`; choices in D14). Open: the slices under "Out of scope".

## File rules (macos-app skill, history-storage.md)

- One writer: the app. `AutoGit --dry-run` prints its lines and no longer writes the store (rows with source `cli` from version 1 stay). Readers outside the app open read-only (`sqlite3 -readonly`).
- At open: `journal_mode=WAL`, `synchronous=NORMAL`, `foreign_keys=ON`, busy timeout 5 s. A new file sets `auto_vacuum=INCREMENTAL` before the first table; migration 2 sets it and runs one `VACUUM` after its transaction, so an old file gets it too. `prune` ends with `PRAGMA incremental_vacuum`.
- A file that SQLite reports corrupt (`SQLITE_CORRUPT`, `SQLITE_NOTADB`) is moved aside with its `-wal` and `-shm` files as `<path>.corrupt-<unix ts>`, and a new file opens once; the app shows one alert that names the moved file. No retry loop.
- Times are INTEGER Unix seconds in UTC, not text. Migration 2 converts the version 1 ISO text.

## Schema (user_version 2)

Version 1 is the current `actions` table (file at user_version 0 with an `actions` table counts as version 1). Migration 2 rebuilds it.

```sql
CREATE TABLE passes(
  id INTEGER PRIMARY KEY,
  started_at INTEGER NOT NULL,       -- Unix seconds UTC
  finished_at INTEGER,                  -- NULL: running, or the app quit mid-pass
  source TEXT NOT NULL,              -- app | cli | backfill
  trigger TEXT,                      -- schedule | run_now | dry_run; NULL for rows from version 1
  dry_run INTEGER NOT NULL,
  error TEXT                         -- the pass failed before any action (config, gh, query)
);
CREATE INDEX passes_live ON passes(dry_run, started_at);

CREATE TABLE actions(
  id INTEGER PRIMARY KEY,
  pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
  at INTEGER NOT NULL,
  kind TEXT NOT NULL,                -- approve | merge | skip | error (later: update_branch, rerun, notify)
  repo TEXT, number INTEGER,         -- NULL for a pass-level error
  head_sha TEXT,                     -- the commit acted on, when known
  ok INTEGER NOT NULL,
  detail TEXT NOT NULL,              -- the log line or the error text
  data TEXT                          -- JSON, kind-specific: {title, author, reason} on approve, merge, skip (D16); NULL when none
);
CREATE INDEX actions_pass ON actions(pass_id);
CREATE INDEX actions_pr ON actions(repo, number, at);

CREATE TABLE pull_requests(          -- the user's own PRs; replaces the my-prs.json cache
  repo TEXT NOT NULL, number INTEGER NOT NULL,
  url TEXT NOT NULL, title TEXT NOT NULL, base TEXT NOT NULL, head_sha TEXT NOT NULL,
  state TEXT NOT NULL,               -- open | merged (the app merged it) | left (no longer open: merged or closed elsewhere)
  is_draft INTEGER NOT NULL, ci TEXT, approvals INTEGER NOT NULL, review_decision TEXT,
  merge_state TEXT NOT NULL, unresolved_threads INTEGER NOT NULL,
  labels TEXT NOT NULL, linear_keys TEXT NOT NULL,   -- JSON arrays
  default_merge_method TEXT NOT NULL,
  updated_at INTEGER NOT NULL,          -- GitHub's updatedAt
  first_seen INTEGER NOT NULL, last_seen INTEGER NOT NULL, left_at INTEGER,
  PRIMARY KEY(repo, number)
);

CREATE TABLE pr_events(              -- one row a field change of a stored PR
  id INTEGER PRIMARY KEY,
  repo TEXT NOT NULL, number INTEGER NOT NULL, at INTEGER NOT NULL,
  field TEXT NOT NULL,               -- state | ci | approvals | merge_state | is_draft | head_sha
  old TEXT, new TEXT,
  handled_at INTEGER                    -- set by a consumer (notifications); NULL = not handled
);
CREATE INDEX pr_events_pr ON pr_events(repo, number, at);
```

Migration 2 data: one `passes` row a distinct `(pass_started, dry_run, source)` of the old table; `finished_at` = the max `at` of its rows; `trigger` NULL; `error` NULL. Each old action row moves with its `pass_id`; `url` is dropped (it is `https://github.com/<repo>/pull/<number>`). A pass-level error row (repo NULL) stays an action row. `PRAGMA foreign_keys=ON` at each open.

## Store API (AutoGitCore, tests for each)

- `beginPass(source:trigger:dryRun:at:) -> Int64`, `finishPass(_:at:error:)`.
- `insert(_ action: ActionRecord)`: `ActionRecord` gets `passID`, `headSHA`, `data`; loses `passStarted`, `dryRun`, `source`, `url` (computed).
- `lastLivePass() -> PassSummary?`: the latest pass with `dry_run` 0 and at least one action or an error, its start time and counts. Replaces `RunSummary`; the menu line stays the same.
- `lastLivePassStart() -> Date?`: replaces the `lastPass` UserDefaults key; delete that key's code.
- `passes(limit:)` and `actions(passID:)`: for the Activity window (later slice).
- `savePRs(_ prs: [PullRequest], at:) -> [PREvent]`: upsert open PRs; a stored open PR missing from the list becomes `left` with `left_at`; one `pr_events` row a changed field; returns the new events. The first sight of a PR writes no event.
- `markMerged(repo:number:at:)`: after a successful merge.
- `openPRs() -> [PullRequest]` and `lastPRSave() -> Date?`: My PRs shows these at launch. Delete `Paths.cache`, the `my-prs.json` write and read, and `GitHub.Fetch.json` if nothing else uses it.
- `prune(now:)` at app launch: delete dry-run passes older than 7 days and skip actions older than 30 days.

## Callers

- `AppModel.pass`: begin, insert each action as now (also the text log line, unchanged in this slice), finish with the error. `trigger` is `schedule` or `run_now`.
- `DryRunModel`: begin with `dry_run` 1, trigger `dry_run`, source `app`; finish. `CLI`: no store writes (one writer).
- `PRsModel.apply`: `savePRs` on each successful fetch; init reads `openPRs`.

## Out of scope (later slices)

Activity window and the Open Log change (needs a UI pick), notifications, update branch, staging tracker, CI rerun, status JSON, removing the text log.
