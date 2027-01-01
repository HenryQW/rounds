# AGENTS.md

Rounds: a native macOS 27 background app that shows the live state of AI coding sessions (Claude desktop, Codex, herdr agents) in an edge drawer.

| Need | File |
|---|---|
| Behaviour (data sources, classification, UI); change it in the same commit as the code | `docs/spec.md` |
| Product words and the standard states | `GLOSSARY.md` |
| Owner of each module and rule | `docs/architecture.md` |
| Automation (approves and merges PRs; a part of Rounds, off by default) | `docs/auto-git/requirements.md`, with its decisions and design beside it; its words are in `GLOSSARY.md` |

## Build and test

- `scripts/test.sh` runs the tests. `scripts/check-docs.sh` and `scripts/check-commits.sh <range>` run the text and commit checks that CI runs.
- `scripts/bundle.sh --install` builds and installs `Rounds.app`; relaunch with `pkill -x Rounds; env -i open /Applications/Rounds.app`.
- `bash scripts/check-style.sh` checks the Automation views and the shared looks (its default folders: `Sources/AutoGit`, `Sources/RoundsUI`) against `docs/auto-git/design.md`. A look that Rounds and Automation both use lives in `RoundsUI`, one time.
- Linker "search path ... not found" warnings are harmless.

## Judgment rules

- Design change: show up to three mockups, mark one as recommended, and build only after the user picks one.
- Native SwiftUI and AppKit components with default styling first. Colour is information: orange means needs input, blue means running; hover is grey, selection is the accent.
- UI copy: Title Case for buttons, menu items, picker options, tabs and window titles; sentence case for setting names, toggles, explanations and status text. Each setting row has a one-line explanation (`described`), and its control is at the right edge; the steps of Auto Review, Auto Merge and Workflow have their own columns (`RuleRow`). Each page takes its width, gaps and edges from `PageLayout`; a page has no layout value of its own.
- Say each fact once in the UI. A state the user must act on shows in the pill; a seen state does not alert again.
- Docs and UI copy use ASD-STE100 Simplified Technical English. A change that makes a doc wrong fixes it in the same commit, or moves the doc to an `archive/` folder. Record each owner decision on Bouncer mode in `docs/bouncer-mode/decisions.md`.
- Commit each change; never push without the user's go-ahead.

## Running the app

- An agent opens the installed app only with `env -i open`. Plain `open` gives the app the environment of the agent, its Orca session and tokens included.
- A test copy never reads the real Keychain items. Do not remove `RoundsLinearKeychainHelper` from a signed build to get a direct read, and do not write one: each unknown code signature shows the user a Keychain prompt.
- Screenshots: the window only (`screencapture -x -o -l <window id>`), never the full screen; delete them after review.
- Never send keys or move the pointer while the user is active (`HIDIdleTime`).
- The global shortcut may be empty on purpose (a stored `null`); restore it after a temporary change.
- Automation: never click Start… (the status row of the session window, the head of the page Automation in the Rounds window), Start in its alert, or Run Now, and never start a live pass. A live pass approves and merges real PRs; only the user starts it. Check with Dry Run, `Rounds --house-rules-dry-run` or a demo scene.
- Never touch `~/.claude/settings.json` or `~/.codex/` except through the app's Settings install.
