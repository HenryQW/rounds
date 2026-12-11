# One SQLite data store with versioned migrations

All app data that is not configuration lives in one SQLite file, `~/Library/Application Support/Auto Git/auto-git.sqlite`: passes, the actions of each pass, the user's PRs and the changes of those PRs. Configuration stays in `config.json` (the user edits it) and the scheduler switch stays in `UserDefaults`.

- The schema version is `PRAGMA user_version`. `ActionStore` holds an ordered list of migrations; at open it runs each one above the file's version, in one transaction each, and sets the version. A file newer than the app is an error, never a guess.
- Facts that features read across time (a pass, an action, a PR state, a PR change) are tables with typed columns. Data that only one kind of row needs goes in a JSON `data` column, so a new action kind needs no migration.
- One writer, the app (the CLI only prints), with WAL, `synchronous=NORMAL`, incremental auto-vacuum, Unix-second times and a corrupt file moved aside, as the macos-app skill (`history-storage.md`) says.
- Rows that only repeat (skips, dry runs) are pruned at launch; approvals, merges, errors and PR changes are kept.

Cost: a schema change is a migration with a test, and the app cannot open a file from a newer build. Rejected: a JSON cache a feature (no history, no query, no atomic update), and Core Data or a package (Command Line Tools only, ADR 0001; the system `SQLite3` is enough).
