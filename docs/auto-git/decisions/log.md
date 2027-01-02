# Decision log

Append only. One entry per decision: `D<n>`, date, the question, the options, the choice, and the evidence.

## D1: Command Line Tools only

- Question: build with Xcode or with SwiftPM on Command Line Tools?
- Choice: SwiftPM and `make` on Command Line Tools (ADR 0001).

## D2: One GraphQL call for My PRs

- Question: `gh search prs` plus one `gh pr view` per PR, or one `gh api graphql` search?
- Choice: one GraphQL search query (`MyPullRequests.query`), probed read-only on 2026-12-07. Limit: first 100 PRs and 100 checks per PR.

## D3: Refresh My PRs always, not only while the window is open

- Question: the menu shows a PR count, so the data must exist without the window.
- Choice: one app-wide refresh every 5 minutes, plus one when the window opens and on Refresh.

## D4: No demo mode

- Question: the template asks for `--demo` before UI checks.
- Choice: skipped. The app reads real data only, and a check never needs Start. Add it when screenshots must not show real data.

## D5: Ad hoc signing

- Choice: `make app` signs ad hoc. The app needs no macOS permission, so a new signature at each build loses nothing.

## D6: Linear keys from PR text, not from the Linear API

- Question: ask Linear for issues linked to each PR, or read keys from the PR's own text?
- Choice: read the title, head branch and body (one GraphQL query, no Linear token). Config keys `linear_workspace` (default empty: no keys show until the user sets it) and `linear_team_keys`; the script ignores both.

## D7: Rename to Auto Git

- Choice (user): Auto Git, `com.henryqw.auto-git`, executable `AutoGit`. Approve is one function of it; merge is the second.

## D8: Passes run in the app, not in launchd and Python

- Question: keep the launchd job and the Python script, or run the passes in the app?
- Choice: in the app, in Swift, with `gh` through `Process` and one GraphQL query. Start with launchd failed when the plist moved during a rename; one process and one rule set (the Python rules ported with their tests) remove that class of failure. Cost: passes run only while the app is open, so Settings has Open at login.

## D9: My PRs speed

- Measured 2026-12-07: before, each refresh ran `gh auth status`, `gh api user` and the search API (about 2 s, spinner until done). Now one `viewer.pullRequests` query with the account in it; `gh auth status` only after a failure; the last list shows at once from memory or the cache file. The query takes about 1.6 to 2 s; `mergeStateStatus` costs about 0.5 s of it.

## D10: Record each action at once, in SQLite and the log

- Problem (2026-12-07): a pass approved 17 PRs and then hung in `Process.waitUntilExit` after `gh` exited. The pass wrote the log only at its end, so nothing recorded the approvals.
- Choice: `Shell.run` waits on `terminationHandler`, not `waitUntilExit`. Each action goes to a SQLite table (system `SQLite3`, WAL, no package) and the text log as soon as it finishes. The menu summary still reads the log (lines keep the pass stamp). Dry runs add rows with `dry_run` 1, so a check can see them.

## D11: The menu summary reads SQLite

- Question: keep the "Last pass" menu line on the text log, or read the SQLite record (D10)?
- Choice: SQLite. The summary counts the rows of the latest live pass (`dry_run` 0, greatest `pass_started`), so dry runs and backfilled rows of older passes do not change it. The text log stays for people to read (Open Log), and the app no longer parses it.

## D12: Data store v2

- Question: how to store the data that later features need (pass history, PR states and changes) without a new file each time?
- Choice: one SQLite file with versioned migrations (ADR 0002). Tables `passes`, `actions`, `pull_requests`, `pr_events`; kind-specific data in a JSON `data` column. It replaces the `my-prs.json` cache and the `lastPass` default. Schema and slices: `docs/plans/data-store.md`.

## D13: Follow the macos-app skill and Rounds

- Henry (2026-12-08): use the macos-app skill, and follow `~/Git/HenryQW/Rounds` for updates and general design.
- Choice: updates use Sparkle with Stable and Beta channels, a signed DMG and a Homebrew cask in `HenryQW/homebrew-tap` (skill `shipping.md`, `channels.md`). The design follows the Rounds language (`DESIGN.md` there): native parts, hairlines over fills, colour only for state, Settings with a sidebar. The data store follows `history-storage.md` (D12).

## D14: Data store v2 choices

- Question: what the plan (D12) did not settle, found while building it.
- Choice:
  - `pull_requests.ci` keeps GitHub's rollup state (NULL: no checks), so `openPRs` rebuilds each PR exactly. The `old` and `new` text of a PR event is the column value as text (`is_draft` 0 or 1).
  - A pass that cannot begin in the record does not run; the alert names the cause. A config error ends its pass with the error, so the next try waits one interval (before, it came back at each 30 s tick).
  - Start and Run Now both write trigger `run_now`.
  - `actions.data` stays NULL until a reader needs it.
  - The models share one connection (`SharedStore`). Its alerts wait for the run loop, because `NSApp` is nil while the app starts.
  - The record holds no GitHub login, so the menu shows "GitHub: checking" until the first fetch after launch (about 2 s).

## D15: One window with a sidebar, Rounds colour roles

- Question (2026-12-08): which window model (mockups A, B, C in `.context/mockups`), and which colour model: DESIGN.md P4 (yellow warning, red error) or the Rounds roles that D13 adopts?
- Choice: A (Henry picked it). One "Auto Git" window with a sidebar: My PRs, Dry Run, Activity, then the Settings pages, as the macos-app rule for workspace apps says. One list view (`PRListView`, `PRRow`) serves every list. Activity reads the record and replaces Open Log. The app shows a Dock icon while the window is open, as Rounds does. Colours follow Rounds; DESIGN.md P4 changes. Rejected: B (three toolbars to keep the same, a window for each feature), C (custom panel, weak keyboard and VoiceOver path). Plan: `docs/plans/ui-window.md`.

## D16: Window slice 1 choices

- Question (2026-12-08): what the plan for D15 (`docs/plans/ui-window.md`, slice 1) did not settle, found while building it.
- Choice:
  - No `Settings` scene. Settings… in the app menu (`CommandGroup(replacing: .appSettings)`, Command-comma) opens the Auto Git window on All Settings. A scene kept only to forward to the window would open a window first.
  - The sidebar names the one Settings page "All Settings" until slice 2 splits it.
  - The shared list is a `ScrollView` of rows, as in Rounds, not a `List`: a `List` row has no grey hover fill (AGENTS.md) and its own insets, so the Rounds edges (16, 40, 60 pt) do not hold. The keyboard path is explicit: `focusable`, `onKeyPress` for the arrow keys and Return, `onCopyCommand` for Command-C.
  - Command-F is a key equivalent in the window that focuses the search field (`searchFocused`, macOS 15 and later).
  - The sidebar keeps the system sidebar toggle. Without it the Settings page has no toolbar item, the title bar shrinks, and the sidebar moves up 24 pt when the page changes (DESIGN.md P6).
  - `actions.data` holds `{title, author, reason}` (`ActionInfo`) for approve, merge and skip rows (D14 kept it NULL until a reader needed it; Activity is that reader). The author is left out on the user's own PRs; the reason is only on skips. The approve search asks for `title` and `updatedAt` too.
  - `MergeBlock.text` is plain words ("needs approval", "behind base"), the same in the log, the record and the rows; the separate short chip text is gone.
  - The log line parser (`LogLine`) is gone: Dry Run no longer shows log lines, and nothing else read them. The pass counts keep their own kind (`PassSummary.Kind`).
  - Demo mode now exists (it replaces D4): screenshots must not show real data. Its record is a new file in the temp folder, made at each launch through the app's own store and pass code; `GitHub.fetch` and `GitHub.write` return placeholder data or a refusal, so no `gh` runs.

## D17: Window slice 2 choices

- Question (2026-12-08): what the plan for D15 (`docs/plans/ui-window.md`, slice 2) did not settle, found while building it.
- Choice:
  - The toolbar of every Settings page keeps the title "Settings" and the path of `config.json`; the page header names the page. The toolbar keeps the same items on every page (D16), and `toolbar(removing: .title)` needs macOS 15.
  - One save bar for all four pages: Save writes every unsaved change, whatever page it is on, so the bar shows on each Settings page while any change is not saved. It says "Changes are not saved." and no count: a count needs a field-by-field diff that nothing else uses.
  - A list setting (authors, owners, branches, team keys) shows its name and explanation as the first row of its group, above the list, in place of a section header and footer.
  - Pass every is a number field with a stepper, as in Rounds: 1 min steps to 1440 are slow with arrows only. The value stays in 1 to 1440.
  - The demo scenes of the Settings pages are `general`, `auto-approve`, `auto-merge` and `linear`; `settings` is gone. A scene opens General through Settings… and then selects its page in the sidebar.

## D18: Open PR count in the menu bar

- Question (2026-12-08): what shows next to the menu bar icon when the user asks to see the open PRs there (mockups A, B, C in `.context/mockups/menubar.html`)?
- Choice: A (Henry picked it). The open PR count only, for example "5": the shortest label, one fact, the same number as the My PRs badge. A switch on the General page, off by default. It is a display preference, so it lives in user defaults and applies at once, as Open at login does, not in `config.json`. Rejected: B (open count and a failing count with a cross; the item changes width when CI fails), C ("2/5", ready of open; a fraction needs a second read).

## D19: Fewer and smaller gh calls

The one call of a pass is now several calls (D89).

- Question (2026-12-08): how to cut the number and the size of the `gh` calls with no change to what the user sees? Measured on live data: a pass fetch is 79,235 B of JSON, and 45,109 B of it is the check list (`statusCheckRollup.contexts`) of 34 teammate PRs. A refresh is 19,068 B, and PR bodies are 14,492 B of it (83 % of the gzip bytes).
- Choice:
  - Teammates' PRs ask only the check rollup state. SUCCESS gave the same answer as the old check-by-check rule on all 34 live candidates. The `Check` type and its rule are gone.
  - Own PRs always ask `id` and `lastEditedAt`. `PRsModel` keeps the bodies of the open PRs by PR id. A fetch with a cache asks no bodies; a PR that is new or edited since (other `lastEditedAt`) gets its body in one more call (`nodes(ids:)`). A fetch with no cache (launch, Dry Run, `AutoGit --dry-run`) asks the bodies in its one call. A failed body call fails the fetch (GEN-3).
  - One timer: each 30 s tick runs a pass when it is due, then refreshes when the last fetch (a pass or a refresh) is 5 minutes old. So a pass replaces a refresh, and the wake path refreshes stale data too. Opening My PRs refreshes when the data is more than 1 minute old or the last fetch failed; a saved setting skips the wait, because it changes the sections and the Linear keys. Refresh and Command-R always fetch.
  - A merge no longer starts a refresh: the merged PR leaves My PRs at once, and the next fetch confirms it.
  - Rejected: filter the search with `-reviewed-by:@me` (it would hide PRs with a dismissed approval or a comment-only review from the user); drop the body as a key source (breaks PRS-4); a cache shared by every caller (hidden state; Dry Run and the CLI stay stateless).

## D20: Activity and shared list glitch fixes

- Question (2026-12-08): Henry asked to find and fix glitches in the UI, mainly Activity, and allowed items to move. Found with demo screenshots (`--demo-open`, `--demo-select`, `--demo-search`, `--demo-size`, new for this check because the terminal has no Accessibility permission).
- Choice:
  - The Live and Dry Runs picker moves from the top of the content to the toolbar: in the content it had no bar, and scrolled rows showed through it. In the toolbar it is the page's one control, as Refresh is on My PRs (LST-1).
  - A section header that does not fit one line puts its note under its title; before, both were cut ("Sch…", "7 ski…").
  - While a search runs, the fold line does not show: search opens every fold, so the line did nothing and its count ("7 skipped") was not the count of the matches.
  - Every row mark fits a 12 pt box: the Skipped symbol was wider and pushed into the title.
  - A Dry Runs header shows only its time: every pass in that scope is a dry run.
  - Kept: at the 600 pt minimum width the toolbar folds the search field into a button, as on My PRs; that is the system toolbar.

## D21: Rerun Failed Jobs, and marks at their own size

- Question (2026-12-08): Henry asked for a row menu item on My PRs that reruns all failed jobs of a failed PR, and to fix the open points of D20.
- Choice:
  - Rerun Failed Jobs is in the row menu of a PR with failing CI only. It lists the runs of the head commit (`gh run list --commit`) and reruns each failed, timed-out or cancelled one with `gh run rerun --failed`: the same as GitHub's "Re-run failed jobs" button, one call per run. Then My PRs refreshes after 5 s, the time GitHub needs to start the jobs, so the mark shows them running. A failed check from another CI service cannot be rerun with `gh`; the alert says so.
  - Rejected: rerun whole runs (passing jobs would run again); a toolbar button for all failing PRs (one PR at a time keeps the effect clear; Henry asked for the row menu).
  - Row marks keep their caption size; only a symbol wider than 12 pt shrinks to fit (D20 made every mark 12 pt, which made the checkmarks heavier).
  - The search field that folds into a button at the 600 pt minimum width stays: it folds on Dry Run too, with only one toolbar button, so it is the system toolbar's width rule, not a control that takes its room.

## D22: Merged page

- Question (2026-12-08): how does the app show how many PRs the user merged, per repo (mockups A, B, C in `.context/mockups/merged.html`)?
- Choice: A (Henry picked it). A sidebar page "Merged" after Activity (Command-4): the numbers, merged per week and merged per repo, all bars in the accent colour (DESIGN.md P4). A click on a repo filters the numbers and the week chart; Return or a double-click opens the repo's merged PRs on GitHub.
  - Source: GitHub search (`is:pr is:merged author:@me`), not the record's merge rows: it also counts merges done by hand or before Auto Git. The merges stay in the record (schema version 3, MGD-2), so a fetch asks only the spans that the record lacks, and opening the page fetches at most once an hour (D19 spirit). Search lists at most 1000 hits, and the user merges about 2000 PRs a year, so a bigger window is asked in halves.
  - The selected repo is the repo filter: the arrow keys move it, Escape clears it, Return opens it. The selected row has a semibold name and the only accent bar, as in the mockup, not the accent row fill of the lists.
  - The numbers and the bars count only merges inside the range (the last N days); the first week bar can be a part of a week.
  - Rejected: B (week bars stacked by repo with five series colours that carry no state, against P4); C (a Merged section in My PRs: no week chart, and open and merged PRs share one list and one count).

## D23: Fewer clicks on the lists

- Question (2026-12-08): how to make the list pages take fewer clicks and say more clearly what blocks a PR? Henry picked items 1 to 5 of a proposal. 50 of his last 63 live passes were skip-only, so Activity was mostly folded sections with no news.
- Choice:
  - Activity: two or more finished passes in a row that only skipped share one folded section, "<first> to <last>", "N passes, nothing to do", with one row a pass. A pass with no action at all counts as skip-only (its row says "Nothing to do"). A single such pass keeps its own section, and a running pass never joins a group. The oldest pass of the group names the section, so a new pass keeps the user's fold. In the Dry Runs scope a row has no trigger, as its header has none (D20). The grouping is a pure function in `PRList` with tests.
  - My PRs: Rerun Failed Jobs (PRS-6) and the new Update Branch (PRS-7) are also icon buttons at the end of the row's text while the pointer is on the row or the row is selected. `RowCommand` has an optional symbol and an optional shortcut; Rerun Failed Jobs has Command-Shift-R on the selected row, as a hidden key-equivalent button (as Command-F is) and in the row menu. The text gives the buttons room, in place of an overlay with a background over the title, so the time keeps its column and no custom fill hides text.
  - Update Branch runs `gh pr update-branch` with the gh default, a merge commit. Rejected: `--rebase` (it rewrites the user's branch and needs a force-push of any local copy).
  - CI reasons: `MergeBlock.ciNotGreen` splits into `ciFailing` ("CI failing"), `ciRunning` ("CI running") and `noChecks` ("no checks"), by the rollup state. The approve function's skip reason and the Dry Run approve rows use the same words. "CI not green yet" said neither what to do nor whether to wait. Old records keep their old text.
  - Dry Run: the note of a function that is off ("Auto approve is off") is a link that opens that Settings page. `PRSection.noteTarget` is a plain page id ("auto-approve"), so `AutoGitCore` has no UI types; the page maps it to its sidebar page. The link sits beside the fold button, not in it (no button in a button), and keeps the D20 layout.

## D24: Settings save at once

- Question (2026-12-08): how to make the Settings pages clearer and use fewer clicks? Henry picked items 7 to 9.
- Choice:
  - Dim the settings that have no effect (7). While "Approve teammates' PRs" or "Merge my PRs" is off, the other rows of its page show secondary labels and grey switches, and the switch's explanation says "Off: the settings below have no effect.". Team keys dim while Workspace is empty. The rows stay editable, so the user can prepare the rules before turning the function on.
  - Lists hug their entries (8): one row for each entry, from 1 to 6 rows, then the list scrolls. The fixed 96 pt box is gone.
  - Save each change at once, with Undo (9). The Save and Revert bar, Command-S and the quit alert are gone. A text field saves on Return or focus loss, so a half-typed value is never saved; a value that is not valid stays in its field with a line that names the problem. Undo and Redo use the window's undo manager, and each step writes `config.json`. Quit saves a valid value that is still in a field, because Quit does not end the editing of the field.
  - The interval field no longer moves a value into 1 to 1440: a value out of the range is an error, as for the other fields.
  - The add and remove errors of a list use the same secondary line as the text fields, not red.
  - Rejected: disable the rows that have no effect (blocks preparing the rules); keep Save (one more click for each edit).

## D25: Merge and Close from My PRs

- Question (2026-12-08): Henry asked for a quick button on My PRs to merge or close a PR. Which rows, which guard, and where does it go in the record?
- Choice:
  - Inline buttons and row menu items, as Rerun and Update Branch (D23). Merge shows only when GitHub would merge now (not a draft, merge state CLEAN); the Auto Merge bases and label are rules for the automatic merge, not for a merge the user asks for. Close shows on every row.
  - Both ask first: a merge reaches other people and cannot be undone, and Close sits next to Merge, so a slip is likely. The alert names the PR, the base and the method, and its button names the action (DESIGN Voice).
  - Merge uses the same arguments as Auto Merge (`--match-head-commit`, the method, `--delete-branch` setting, never `--admin`). Close keeps the branch, so the PR can open again.
  - Each runs as its own pass with trigger `manual`, so every GitHub write of the app is in the record, the log and Activity. A manual pass is left out of the scheduler's last pass and the menu summary, so it does not delay the next pass. The record gets a new action kind `close` and schema version 4 with no table change, so an older build stops at the version check (JOB-7) and does not fail on the new rows.
  - Settings Undo (D24) clears when the Settings page closes, and a save reads config.json first: a change made on disk since the last load or save stays, the new value goes on top of it, and Undo clears, so an old snapshot never writes over the file.
  - The range picker of Merged uses Stocks labels (1M, 3M, 1Y), so it fits at the minimum width, and the minimum window is 28 pt taller (one sidebar row), so the sidebar does not scroll (WIN-1).

## D26: Colour by who acts

- Question (2026-12-08): where can the app use more colour (mockups A, B, C in `.context/mockups/colour.html`)? Henry picked A and asked that each colour improve something: "do not add colour for the sake of adding colours".
- Choice: A, with cuts. Each colour names who acts next (DESIGN.md P4).
  - Reason chips (LST-4): the reason tells the user if they must act (orange), wait for GitHub (blue), fix a failure (red), or do nothing (grey). One pure function maps the reason text to its tone, because Activity reads reasons from the record as text. "Needs approval" is grey, not orange as in the mockup: others must review, so the user waits. A grey chip has no fill, so a normal wait stays quiet.
  - Count chips in Activity headers (ACT-1): an error (red) and a merge (purple) stand out in a long list of skip-only passes. The grouped skip-only section keeps its plain note: it has nothing to tell.
  - The approval mark (LST-2) is green only when the review decision is APPROVED, so "2 approvals" that do not count yet look different from approvals that do.
  - Settings (SET-4, SET-5): a value that is not saved is a failure, so its line is red (D24 kept it grey); a protected merge base is a risk that needs the user, so its warning is orange.
  - Small coloured text uses the role colour 40 % toward black in the light appearance and 20 % toward white in the dark one, from the system colour of the appearance, so Increase Contrast still works. Measured on the chip fill: at least 4.9:1 in light and 5.0:1 in dark (WCAG AA for small text is 4.5:1); plain system green and orange on white are only 2.2:1.
  - Kept out, because they tell the user nothing: sidebar icon tints, section header icons and count colours, row or header washes and other surfaces, the menu bar menu, and the Merged page (it already uses the accent).
  - Rejected: B (a colour for each repo: the colour names no role) and C (coloured surfaces: colour on rows and headers, not on states).

## D27: Row buttons in fixed slots

- Question (2026-12-08): Henry saw the inline buttons of two rows at different places on hover. Why, and what keeps them still?
- Cause: the buttons sat at the end of the row's text, which ends where that row's time and marks column starts, and that column is as wide as the row's own Linear keys; and each row showed only its own buttons, so the same button moved with the others.
- Choice: each page command has one slot on every row, in a fixed order, and a command that does not apply leaves its slot empty; every row's time and marks column takes the width of the widest one (measured with a preference key), so the slots line up (DESIGN P6: controls do not jump). Rejected: buttons over the time and marks column (they would hide the clickable Linear keys).
  - Also (same day): `ViewThatFits` measures a row by its ideal width, which is the whole title, so a long title took the narrow layout in a wide window and its buttons left their slots. The wide layout now has an ideal width of its 300 pt minimum, so the narrow layout shows only when the row is narrow (LST-2). Demo mode has one long title to show this case.
  - Also (same day): the text gave the buttons room with trailing padding, so a hovered or selected row cut its title and subtitle shorter. The text now keeps its width and fades out under the buttons, from the first button that shows. Rejected: room kept on every row (every title would be shorter all the time).

## D28: UI audit fixes

- Question (2026-12-08): Henry asked for a check of every view for UI bugs. Three reviewers read 25 demo screenshots (every page, light and dark, 880 and 600 pt, selection, hover, search, folds open); the main session checked each finding on screen.
- Choice (fixed):
  - Secondary text in a selected row was pale blue on the accent. It is white at 85 % (LST-2).
  - The text settings (Pass every, Review body, Required label, Workspace) had no field box, so "None" read as a saved value. They are bordered fields, 160 pt wide, in `LabeledContent` as Pass every was; a plain `TextField` label in the grouped form took a narrow column and wrapped even at 880 pt (SET-4).
  - "min" no longer touches the stepper.
  - Demo: the waiting PRs have the merge state GitHub reports for them (BLOCKED), so Merge does not show where it cannot happen; `--demo-open` also opens sections that start folded (Skipped).
- Not changed: the counts in a pass header stay the pass's counts during a search (they describe the pass, not the matches); the first week bar of Merged can hold part of a week (noted, no rule broken); the gap between the Merged range picker and Refresh differs between captures (cause not found).

## D29: The reason that needs action first

- Question (2026-12-08): Henry saw a PR with merge conflicts show "Needs approval". Which reason shows when several block a merge?
- Cause: the merge rule returned the first condition in a fixed list, and the review decision came before the merge state.
- Choice: the rule collects every condition that holds and shows the one the user must act on first, by its LST-4 tone: red (CI failing, merge conflicts), then orange (behind base, changes requested, threads, label), then blue (CI running), then grey (needs approval, base not in merge bases). Within a tone the MRG-1 list order stays. A draft is always "draft". Only the reason changes; a PR merges only when no condition holds, as before. On live data it changed three PRs from "needs approval" or the base note to "merge conflicts".

## D30: Every reason on a row

- Question (2026-12-08): Henry asked to see several reasons on a row (mockups A, B, C in `.context/mockups/reasons.html`).
- Choice: A (Henry picked it). Every blocking condition is a chip after the subtitle, the one to act on first first (D29), grey ones as quiet text; chips that do not fit fold into "+N" with a tooltip (D66 replaces this fold). Dry Run and Activity merge skips show the same chips: the skip stores its reasons as one text joined with "; " in `actions.data`, so the record needs no new column, and a row from before has one reason. GitHub's BLOCKED and UNSTABLE merge states sum up the review and check rules, so they show only alone (AGENTS.md: say each fact once). Approve skips keep one reason: their rules stop at the first. Rejected: B (first reason and a count; a second problem needs a hover), C (a fixed strip of four check marks; new symbols, and green on most rows says nothing, D26).

## D31: Open PRs in the menu

- Question (2026-12-08): Henry asked for an option to show the open PRs in the menu bar menu (mockups A, B, C in `.context/mockups/menu-prs.html`).
- Choice: A (Henry picked it). A General switch, off by default, puts the open PRs in the menu by section (Ready to merge, Waiting; no drafts), at most 8, then "Open My PRs" or "Show All N in My PRs". Each item uses native menu parts, checked with `--demo-menu` screenshots: the CI mark in its state colour (a non-template image with a hierarchical colour, so the cross of "CI failing" shows), the repo and number as the item's second line (a second `Text` in the button label), and the first reason as the menu badge. The badge is grey: a menu badge has no tone, and the mark already carries the colour. Titles are cut at 50 characters, because a menu does not cut text and would grow to the longest title. Rejected: B (a submenu; each PR needs a hover), C (only the PRs that need the user; a PR you look for may be missing).

## D32: Sections by who acts, the needs-you dot, part weeks

- Question (2026-12-08): Henry asked for the next UI round (mockups in `.context/mockups/next.html`). Items 2, 3 and 7: how My PRs shows who acts, what the menu bar count says, and how Merged shows a week that is not full.
- Choice: 2A, 3C and 7A (Henry picked them).
  - 2A: My PRs has the sections Needs you, Ready to merge, Waiting on others and Drafts (PRS-1). A waiting PR goes by its first reason (MRG-3, D29): red or orange is Needs you, blue or grey is Waiting on others. The menu (MNU-3) uses the same order. The top of the list is what the user does next.
  - 3C: the menu bar keeps the open count (MNU-2), and the icon gets a small orange dot while Needs you has PRs. Orange names the user's move (D26), so this is the one colour in the menu bar. A status item draws a template image in one colour, so the icon with the dot is a non-template image. The dot shows only with the count setting on, so the menu bar does not change for a user who keeps it off.
  - 7A: the first and the current week of Merged, when the range covers fewer than 7 of their days, are the accent at 40 %, with "Part week, N of 7 days" in the tooltip and VoiceOver (MGD-1). D28 noted the short first week; a short bar no longer reads as a slow week. `--demo-merged-repo <n>` sets the repo filter, so a screenshot can check it (WIN-4).
- Rejected: 2B (Ready to merge first; ready PRs often need no action when Auto Merge is on), 2C (one Waiting section sorted by tone; the split does not show), 3A (the count of PRs that need the user, in orange; the open count goes), 3B (two counts, "2 · 6"; it needs a second read), 7B (drop the part week at the start; the range then shows up to 6 days fewer than its name).

## D33: Notifications and row progress

- Question (2026-12-08): Henry asked how Auto Git tells the user about PR changes, and how a row action shows that it runs (mockups 1 and 6 in `.context/mockups/next.html`).
- Choice: 1B and 6A (Henry picked them). One summary notice for each fetch or pass ("2 PRs changed: 1 CI failing, 1 merged"), and a blue progress chip on the row while its `gh` call runs ("Merging…"). Run Now from the menu ends with the same notice, so it needs no new alert (NTF-1, NTF-2).
  - The rule is one pure function in AutoGitCore (`Notice.summary`), with tests. A pass skips the notice of its own fetch and posts one notice for the fetch and its actions.
  - A merge counts as a changed PR when the fetch also found a change; else the title is "Pass done", as mockup 6A shows. Approvals by the pass and a new APPROVED review decision on the user's PR share one "approved" count: both say that a PR is approved.
  - A click opens My PRs through the View menu item, the path that the demo scenes use, because a notification has no SwiftUI `openWindow`.
  - A busy row has no commands, so a second click cannot start the same action again.
- Rejected: 1A (one notice for each event: noise in a busy pass), 1C (a switch for each of six events: six more settings rows), 6B (a status line in the toolbar subtitle: seen only while the window is open), 6C (an animated menu bar icon: says little).

## D34: PR details in place

- Question (2026-12-08): how does a My PRs row show which checks fail, who reviews, and the open threads (mockups 4A, 4B, 4C in `.context/mockups/next.html`)?
- Choice: 4A (Henry picked it). Space or Show Details opens the selected row in place: a panel below the row inside the list, so the window does not resize and it works at 600 pt (PRS-9). It shows each failed or running check (a click opens its page) and the count of passed ones, each reviewer and their state, the unresolved threads and the Linear keys. Rejected: 4B (a 200 pt pane on the right; at 600 pt the titles get short), 4C (a popover; it hides the rows under it and closes on the next click).
- Data: one `gh api graphql` call for that PR only, when its row opens. The pass and the refresh do not ask the check list, because D19 measured it as most of the bytes; the user opens few rows, so a small call for each opened PR costs less. The app keeps the details by PR URL and head commit, and opening again fetches again after 60 s, the same age at which opening My PRs refreshes (PRS-3). A requested reviewer replaces their earlier review, because GitHub asks them again.

## D35: Review fixes for D32 to D34

- Question (2026-12-08): an independent review (Fable 5.2) of the three parallel slices found one P1 and five P2 bugs; the main session checked each in the code.
- Choice (fixed, with tests where the core holds the rule):
  - A PR in conflict read UNKNOWN after each push to its base and DIRTY again on the next fetch, so each push posted "merge conflicts" again. Notices compare with the last merge state that is not UNKNOWN (`Notice.steady`, `Notice.known`).
  - The notice click handler was set only when a notice was posted, so a click on a notice from an earlier run did nothing. It is set at launch.
  - A pass that fails with the same error as the pass before (offline after a wake) posts no notice again.
  - The details query asks `totalCount`; more than 100 checks shows "N more on GitHub". Check URLs decode as text, so an empty URL is no link and not a parse error.
  - The details fetch runs in a task that the model owns and keeps its result only while the entry still waits for that head commit, so a closed row or a new commit cannot leave a spinner or a false gh error.

## D36: The signing identity lives in 1Password

- Question (2026-12-08): Henry ran `make cert` and asked to save the identity in 1Password and reuse it.
- Choice: `Scripts/make-cert.sh` imports the identity from the 1Password item "Auto Git code signing certificate" (a `p12` file and a `p12 password` field, as Rounds keeps its certificate) when the item exists, so each Mac and each new keychain signs as the same app and keeps its macOS permissions. With no item, it makes a new identity and saves it before the import; it refuses a local identity that 1Password does not hold. The account and vault come from `~/.config/app-signing.env`, so the public repo names neither. The password reaches `op` on stdin, never as an argument.
- The identity from the first `make cert` is replaced, not exported: `security export` exports every identity of the login keychain (five here), one prompt each, and nothing is signed with it yet. `--replace` deletes it, with its trust setting.
- Known gap, as before: `security import -P` takes the p12 password as an argument for the moment of the import.

## D37: Sparkle updates and releases, as in Rounds

- Question (2026-12-08): Henry asked for Sparkle in Auto Git, as Rounds has it.
- Choice: the `macos-app` release template, as Rounds uses it. Sparkle 2.10.1 (the Rounds version), the Stable and Beta feeds on GitHub releases, `release.yml` on a `v` tag (DMG, signed appcast, cask `auto-git` in the Homebrew tap), `beta.yml` on each push to `main`, the weekly tap token check and the commit subject check. The Updates settings and Check for Updates… copy Rounds, so no mockups.
- Auto Git keeps its Makefile in place of the template's `bundle.sh`: `make app` puts Sparkle.framework in the bundle, writes the version from `VERSION` (or `APP_VERSION` and `APP_SHORT_VERSION` from `beta.yml`) and signs with `--deep`. The workflows run `make app`, and their output goes to `.build/`.
- The hardened runtime is off: its library validation stops an app with no Team ID from loading Sparkle.framework. The app has no entitlements that need it.
- The Sparkle key lives in 1Password ("Auto Git Sparkle EdDSA key", its password field; the scripts read the field by its ID `password`, because op does not keep the label of a field with the password purpose), as the signing identity does (D36). `Scripts/release-secrets.sh`, which the user runs, makes or reads the key, writes `SUPublicEDKey`, and sets the three CI secrets from 1Password on stdin; the agent never holds them.
- Known gap, as in Rounds: Sparkle's gentle reminders are not set up for a menu bar app, so a scheduled check shows Sparkle's window at once.
- Left out: a website and the one-line install script (Rounds has them); the download is the GitHub release.

## D38: "no auto-merge into X" in place of "base X not in merge bases"

- Question (2026-12-09): Henry found "base main not in merge bases" too long and not clear.
- Choice: "no auto-merge into main". It says what Auto Git does not do and names the branch; the fix is the Auto Merge setting Base branches. "Merge bases" read as the git term (the common ancestor of two commits). Older rows in the record keep the old text, which stays grey like any other text (LST-4).

## D39: Skip keywords for auto approve

- Question (2026-12-09): Henry asked to skip the approval of a PR whose title or body has a keyword.
- Choice: one list in Auto Approve, as Excluded base branches is. A match is a substring in any case: a team writes "WIP", "[wip]" or "Do not approve" in many forms, and a word-boundary or regex match would need more explanation than it saves. The reason names the keyword and where it was found, so Dry Run shows why.
- Data: the approve search asks for `body` only when the list has a keyword. Bodies are most of the bytes (D19), so an empty list costs nothing. The body is not cached across passes as My PRs bodies are: teammates' PRs change often and a pass reads them every interval.
- Rejected: a label to skip (the user asked for text in the title or body; Auto Merge already has a required label), a regex field (hard to explain in one settings line).

## D40: Skip paths for auto approve

- Question (2026-12-09): Henry listed changes that a person must review: database schemas, environment config and pipelines, hand edits to a generated gateway config, breaking message and API contracts, and bulk data operations. How does Auto Git keep away from them?
- Options: 1 skip by changed file path (picked), 2 patterns in the diff text (a diff per PR, brittle, many false hits), 3 skip by a label that a labeler workflow in each repo sets (changes in shared repos).
- Choice: a glob list, as `.gitignore` reads, with `!` exceptions. On the user's teammates' 300 PRs merged since 2026-09-01, a draft list skipped 27 PRs, each one in a risky area. Without exceptions it also skipped PRs that changed only tests, so `!` exceptions exist.
- A path does not tell a renamed field from a new one; any change in a contract folder goes to the user, which is the safe side.
- Data: `files(first: 100)` and `changedFiles` in one `nodes(ids:)` call, only for candidates that pass every other rule, so a pass with no such PR makes no call. Fails closed: more files than listed, or no answer for a PR, is a skip.
- Matching is in any case: repos spell folders in different cases, and a false skip costs one manual review, while a missed match costs a risky approval.

## D41: The row mark shows the PR status

- Question (2026-12-09): in the menu, "Merge conflicts" was a grey badge beside a green CI dot, so a PR that needs the user read as fine. Mockups in `.context/mockups/status-colour.html`.
- Choice: A (Henry picked it). The mark of an open PR takes the tone and a shape of its first reason (PRS-2), in the menu and in My PRs, so the two agree. A ready PR and a draft keep the CI mark. The badge and the chips do not change.
- Why not the reason text in colour (B): macOS draws menu badges with no colour, and a coloured text run in a SwiftUI menu was not proven; a coloured non-template image is what the menu already draws. B would also show two colours on one row (a green CI dot, a red reason).
- CI stays visible: a failing or running CI is a reason chip.

## D42: A shorter menu with one status item

- Question (2026-12-09): Henry found the menu bar menu long and its colour weak (17 rows, three grey status lines). Mockups in `.context/mockups/menu-tidy.html`.
- Choice: A (Henry picked it). The account row and the two status lines become one two-line status item with a dot in the state colour; a click opens Activity, so the Activity item goes. Check for Updates… leaves the menu (the sidebar and the app menu have it). "Open My PRs" becomes "Open Auto Git", which opens the last page. 11 rows with one PR.
- The account shows in the window toolbar; a gh problem replaces the state line in red, so the menu still says when passes cannot run.
- Rejected: B (also drop Dry Run; it is a quick check worth one row), C (same items, only tidier; it keeps the length that Henry asked to cut).

## D43: The app icon

- Question (2026-12-09): Henry asked for an icon; the app had none (a blank grid in the Dock, the sidebar head and Finder). Mockups in `.context/mockups/icons.html`.
- Choice: A (Henry picked it). A purple tile, the colour of "merged" in the app, with a white merge graph whose merged node is a green check: approve and merge in one mark. The tile shape, the grid and the renderer are the release template's, as Rounds uses them, and the colour keeps it apart from Rounds' blue in the Dock.
- Rejected: B (the green seal of the menu bar; says "approved" more than "merge"), C (the Rounds blue with a loop; the two apps would look alike).
- Known gap: an `.icns`, not a layered Icon Composer icon, so the dark, clear and tinted appearances are the system's own treatment of a flat icon.

## D44: UI audit of every page

- Question (2026-12-09): Henry asked for a check of the app window by window. A script captured every page and state (light, dark, the minimum size, a tall window, details, hover, search) with no focus change; two auditors and the main session read the 47 screenshots against DESIGN.md and the requirements, and the main session checked each finding in its screenshot.
- Choice (fixed, each with a before and an after screenshot):
  - The sidebar scrolled at the minimum window size since Check for Updates joined its foot (D37). The minimum height is 456 pt under the toolbar (WIN-1).
  - Two Updates explanations wrapped at the first window size (SET-4). They are shorter (UPD-1).
  - A selected row kept the accent fill in a window that is not active, beside the grey selection of the sidebar. It now has the system's grey selection there (LST-3). `--demo-active-rows` shows the active look in a demo window, which never takes focus.
  - On the accent fill, the approvals and the Linear keys were the secondary colour (pale blue) and "+N" was grey on grey. Both are white, as LST-2 and LST-4 say.
  - The fold chevron of a pass header sat between the two lines when the counts moved under the title. It stays on the title line.
  - The Merged range picker moved 12 pt toward Refresh between the first layout and the layout after a window resize (D28 noted it with no cause). The cause was `.fixedSize()` on the toolbar picker; without it the two layouts are the same pixel for pixel.
  - The reviewer line "changes requested" in the details drew a pencil, a thin slash at that size. It uses the mark of the row (PRS-2).
  - A review of these fixes (Opus 5.5) found that the grey selection of a window that is not active looked like the hover fill, which DESIGN.md P4 forbids. A row there has no hover fill.
- Not changed: a text field that drops under its label at the minimum width (the form adapts; SET-4 covers the first size only); the search field width that differs between pages (the system toolbar sizes it).
- Design changes that the audit proposes wait for Henry's pick (mockups in `.context/mockups/audit.html`).

## D45: Skips by function, no approved PRs, audit polish

- Question (2026-12-09): the design choices of the audit (D44; mockups in `.context/mockups/audit.html`).
- Choice (Henry picked): 1A, list editors as they are, and all of 3a to 3f. The grey selection with no hover fill in a window that is not active (D44) stays.
- 1A: Dry Run has the sections Not approved and Not merged in place of Skipped, and an Activity pass has a fold line for each (DRY-1, ACT-1). Rejected 1B (a leading "Approve ·" or "Merge ·" in each subtitle: longer subtitles, chips fold sooner at 600 pt).
- The Activity fold line: with both kinds, "2 not approved" and "5 not merged"; with one kind, the label alone, because the header chip "N skipped" already has the count (3c, say each fact once).
- Henry: a PR that he already approved must not show, and must not be fetched. On his data 25 of 29 open teammate PRs were such PRs. The approve search has `-reviewed-by:@me` (29 results became 4), and the parser drops an approved PR that the search index still returns, so a second approval cannot happen (GH-5). The rule "already approved" and the `me` argument of `ApproveRules.decide` are gone.
  - Cost: GitHub's search has no "approved by" filter, only "reviewed by". A teammate's PR with a comment or a change request of Henry, or with an approval that a new push dismissed, is no longer approved by Auto Git; Henry approves it by hand. An approval over his own change request was not wanted in any case.
  - Rows of older passes keep the text "Already approved", now grey; skips leave the record after 30 days.
- 3a to 3f: the Update channel picker is as wide as its labels; Rerun Failed Jobs has two arrows, so it does not look like Refresh; a part week is 60 % of the accent in the dark appearance; the Merged name column fits the longest name; the count of a section is the secondary colour (Henry's pick; the audit recommended the tertiary one).

## D46: The house style names and a style check

- Question (2026-12-09): Henry asked to apply the style page of the `macos-app` skill (`design.md`: what a Mac app takes from Linear's design system) to Auto Git.
- Choice: `Sources/AutoGit/Style.swift` has the scales and the looks (`Space`, `Radius`, `Fill`, `lifted()`, `hoverFill`, `sectionLabel()`, `Color.readable`), and the views use these names in place of literal numbers. `make test` runs `Scripts/check-style.sh`, which refuses a shadow, a custom font or colour, a heavy weight, tracking and a corner radius that is not 4, 6, 8 or 12. `DESIGN.md` has the rules (Surfaces; Type, symbols and numbers).
- The look does not change, with one exception: the title of a Settings page loses its tracking of -0.4, because the system font tracks each size itself.
- Waived, each with `// style-ok:` on its line: the two colours of the author link (a system link colour fails 4.5:1 on a selected row), the radius of 2 on the 10 pt bar of the Merged chart (4 makes it a pill), and the tracked section label.
- Left out: `StatusChip` of the starter, because `ChipView` also draws a chip on a selected row. Gaps that are not on the spacing scale (2, 3, 5, 6 and 10 pt in about 25 lines) stay: the check does not read spacing, and a change of row and chip sizes needs mockups and Henry's pick. New code uses `Space`.

## D47: A shot list, and one command for the installed app

- Question (2026-12-10): which repeated steps of the UI work become scripts. In the sessions of D19 to D46 an agent ran the capture commands more than 100 times with a harness that only `.context/` had, and typed the install, relaunch and check steps 32 times.
- Choice: `Scripts/shots.txt` is the list of the 51 demo windows (each page in light, dark, minimum and tall, and each state). The scripts that take them and compare two builds pixel by pixel are in the `macos-app` skill (`ui-checks.md`), because every app of Henry uses them; this repo has only the list.
- `make install-verify` installs, opens the new build in place of the running one, and prints one line. It fails when the signer is not `Auto Git Self-Signed` or `schedulerOn` is not 1.
- Check: the compare of the build before D46 with the build after it gave the same result as the old harness: 35 shots with 0 changed pixels, and the title box of the 16 Settings shots.
- Rejected: the scripts in this repo (a second copy for each app), and a compare in `make test` (it needs a screen that is not locked).

## D48: Fixes of the whole-repo audit

- Question (2026-12-11): an audit of the whole repo found 11 problems; Henry asked to fix all of them.
- A missing `config.json` reads as the defaults, and the first save makes it (SET-2). Before, a new install could not save a setting and each pass failed.
- A `gh` call stops after 120 s (JOB-2). Before, one call that a stalled network held kept `passRunning` on, and no later pass ran until the app quit. A write that stops can still have reached GitHub; the next fetch shows the real state.
- A scheduled pass shows no alert for a config that cannot be read, and a failing log alerts once until a write works (GEN-3). The notice and the red menu dot show a pass error without taking the focus.
- Skips leave the log file (JOB-6): after 4 days they were 14,798 of 14,864 lines, about 150 MB a year with no rotation. The record keeps them for 30 days. Rejected: log rotation (more code for lines that nobody reads).
- An approval names the commit that the rules checked, through the REST reviews call with `commit_id` (GH-6), because `gh pr review` cannot name one. The files query returns its head commit, and files of a newer commit fail closed. Limit: a repo that does not dismiss stale approvals still counts the approval after a new push; that is a branch protection setting of the repo, not of Auto Git.
- The loop of a live pass is `Pass.perform` in `AutoGitCore`, with a test that no approval runs after a failed record.

## D49: Auto Git is a part of Rounds

- Question (2026-12-11): Auto Git and Rounds had 9 release scripts with the same names and different text, and Auto Git took its design and update rules from Rounds. How do the two stay in one state?
- Options: A, two repositories with one shared release kit. B, one repository and one Swift package with two apps and one release. C, one app: Auto Git is a part of Rounds.
- Choice: C (Henry picked it: both serve the same purpose, the best use of the user's attention). `Sources/AutoGitCore` and `Sources/AutoGit` are targets of the Rounds package. `Rounds` calls only `AutoGitFeature` and `AutoGitScenes`.
- Off by default: Rounds has users who do not want an app that approves and merges pull requests. The Rounds General setting "Auto Git" turns it on. While it is off, Auto Git makes no model and runs no `gh`.
- Gone, because Rounds owns them: the updater and its settings (UPD-1), Open at login (JOB-5), the app icon (GEN-4), the release scripts and workflows, the signing identity, the cask and `make`. The menu's last item is Quit Rounds. Command-comma opens Rounds Settings (WIN-3).
- Changed: the minimum macOS is 27.0 (GEN-1). `AutoGit --dry-run` is `Rounds --auto-git-dry-run`. User defaults are in the Rounds domain: Start, the two menu switches and Notify about changes start from their defaults one time. `config.json` and the record keep their paths.
- Kept: the menu bar item and the Auto Git window look and work as before. `scripts/check-style.sh` checks `Sources/AutoGit`; `scripts/auto-git-shots.txt` is the shot list of D47.
- Not brought: `check-private`. The Rounds repository already has text that it refuses, so it cannot be a gate there.
- Source: `HenryQW/auto-git` at `e8fad84` (D48 is its last decision there). Its history stays in that repository.
- Check: one build; 408 tests pass (308 and 7 of Rounds, 93 of Auto Git). In demo mode the Auto Git window opens from the Rounds binary on the scenes that were tried (my-prs, dry-run, activity, merged, general, auto-merge, linear) and takes `--demo-size`; a Rounds scene opens no Auto Git window. Not checked: the menu bar item on a screen, and a live pass.
- Review: a pass that was in its fetch could write to GitHub after the user turned Auto Git off. The pass, each write, the notice and the dry run from the terminal now read the setting first (GEN-2).

## D50: One Settings window, one set of shared looks

- Question (2026-12-12): after D49 the two parts were side by side and not one app (Henry: "brute force", "not coherent"). The user saw two settings places (Rounds Settings, and four pages in the Auto Git window), two Report a Bug buttons and two author lines. The code had two `described` rows, two page headers (one with tracking, one without), two copies of the author line, and a closure between the two windows for the Dock icon.
- Choice: one owner for each. The Auto Git settings are three pages of Rounds Settings, in a sidebar section "Auto Git" (SET-1); the switch of GEN-2 is the first row of the Auto Git page and no longer a row of General. The Linear page is a group of the Auto Git page. The Auto Git window has the lists only, and Settings… at its foot (WIN-1, WIN-2).
- A new target, `RoundsUI`, owns the looks that both parts use: the style scale (`Space`, `Radius`, `Fill`, the hover fill), the settings row (`described`) and page (`SettingsPageForm`), the author line (`Signature`) and the owner of the Dock icon (`AppWindows`). `scripts/check-style.sh` checks it with `Sources/AutoGit`.
- Names: the model is `AutoGitModel` (Rounds has an `AppModel` of its own), and the file of `AutoGitFeature` has its name.
- Not in this change, each needs a design pick: where the PRs that need the user show (the menu bar item or the pill and the session window), one Linear set-up (Rounds reads the workspace and the team keys that the Auto Git page asks for), one GitHub status, Auto Git notices through the Rounds notification channels, and one design file.
- Check: 409 tests pass. In demo mode the Settings window opens on `settings-auto-git` and `settings-auto-approve`, and the Auto Git window opens on `my-prs`. Not checked on a screen: no screen capture in the agent session.

## D51: The PRs that need the user are rows of Last Call; no menu bar item

- Question (2026-12-12): Rounds shows what needs the user in the pill and the session window. Auto Git showed it in a menu bar item with its own count and dot. Where do the PRs that need the user show? Mockups: `.context/mockups/pr-attention.html`.
- Options: 1, the pill and the session window, with no menu bar item. 2, both places. 3, the menu bar item only (D49).
- Choice: 1 (Henry picked it). One count of what needs the user (ATT-1, ATT-2). The state of Auto Git and the commands of the menu are one status row at the foot of the session window (ATT-3). Rounds has no menu bar item again (Rounds spec 5.1).
- Gone with the menu: "Show open PRs in the menu bar", "Show open PRs in the menu" and their user defaults, the list of open PRs in the menu (My PRs has it), `--demo-menu`, MNU-1 to MNU-3.
- Not in the mockup: the More menu of the status row. Run Now and the way to My PRs, Activity and Merged had no other place.
- Rounds owns the counts and the seen marks, and Auto Git owns the rows (ATT-4). A PR row is not a part of the keyboard selection of the session window yet.
- Not in this change: sounds and remote messages for a PR (Auto Git still posts its own notice, NTF-1), and one Linear and one GitHub set-up.
- Check: 409 tests pass. In demo mode the session window is 218 pt taller with `window-prs` (the section, its rows and the status row) than with `window`. Not checked on a screen.

## D52: The name is House Rules

- Question (2026-12-12): Rounds names its top-level things with a word of the bar and keeps the plain word beside it (Last Call, On Tap, Served, Aged, Bouncer). "Auto Git" was the one top-level name outside that pattern, and it names a tool (Git), not what the user gets.
- Options: 1, House Rules. 2, Mixer. 3, On the House. 4, Pull Requests. Rejected before the list: Tab (the UI word), Shaker (the orange pill draws one), names with Pass (one run, in the glossary).
- Choice: 1 (Henry picked it). The feature is a set of rules: Auto Approve and Auto Merge read as two rules under it.
- Renamed: every text the user sees (the Settings section and page, the window, the status row, alerts, the record text "House Rules was turned off"), the docs, the page of the docs site (`/house-rules`), `Rounds --house-rules-dry-run`, the demo scene `settings-house-rules` and `scripts/house-rules-shots.txt`.
- Kept, so that no setting or record moves: the modules `AutoGit` and `AutoGitCore`, this folder, the user default `autoGitEnabled`, `~/.config/auto-git/config.json`, the record `~/Library/Application Support/Auto Git/auto-git.sqlite` and the log. The entries above this one keep the name they were written with.
- The section of the session window stays "Pull requests": it lists pull requests.

## D53: Start asks first, and the state shows in three places

- Question (2026-12-12): House Rules approves and merges real pull requests. A review of the build found three faults, each checked in the code. Start in the status row turned the scheduler on and ran a live pass at once, with no question, beside Dry Run in the same style. The state (Running or Stopped) showed only at the foot of the session window: the head of the House Rules window showed the app icon, the name and the version, and the Settings page showed no state. And while House Rules was on, the session window had two stacked foot bars: a status card that was heavier than a session row and cut its text ("Last pass 3:46 AM · 2 approved, 1 merge…"), and under it the line with "Rounds" and the gear.
- Options for Start: 1, an alert at each Start that says what the first pass does. 2, an alert at the first Start only. 3, no alert, and a first pass that is always a dry run.
- Choice: 1 (Henry asked for all the faults of the review to be fixed). The settings can change between two starts, so the text is built at each Start from `config.json` (`StartPlan` in `AutoGitCore`), and a function that does nothing says so (JOB-1). The alert follows the Merge and Close alerts of My PRs (one `confirm`, now with an optional second button): Start, Dry Run First, Cancel. The button is "Start…", as Merge… and Close… are. Stop asks nothing.
- One state line (`AutoGitStateLine`, words and colours from `StatusLine`) in three places: the status row of the session window (ATT-3), the head of the House Rules window in place of the icon, the name and the version (WIN-2, GEN-4), and the row under the switch on the House Rules page of Settings. Each has the one Start… or Stop button, and each Start goes through the alert.
- The foot of the session window is one line again (ATT-3): the status row has the place of the brand mark, and the gear stays. Dry Run moved into the More menu, so the only button is Start… or Stop.
- No cut text: at 420 pt the name, the state, "12:28 PM · 2 approved, 1 merged", a bordered Start… button, the More menu and the gear need 277 pt of text and have 258 pt. The line shows the most that fits: the time of the last pass goes first, then the counts, then the name; the state word stays. The skips leave the counts of the line when the pass did something else (JOB-4). The full text is in the tooltip, in the window head and in Activity. Rejected: a line that drops the name first (the user must see what is stopped), a borderless Start (it does not read as a button), and text that is cut.
- With House Rules on, a notice of Rounds shows above the line, because the line has no room for it.
- The state words stay "Running" and "Stopped", as the status row had them.
- Left for the join with the other lanes: the More menu has Dry Run (the command) and Dry Run (the page) until the page moves into Activity; the explanation of the switch still says "click Start there".
- Check: 2 new tests of the Start text and one of the state line. Demo captures of `window-prs` (light, dark, 360 pt), `window`, `my-prs` and `settings-house-rules`; the Running state with a build that was changed for the capture only. The alert is not in a capture: its text has the tests. Not checked: a click on Start, and a live pass.
## D54: "House Rules" names one thing, and each service has one set-up

- Question (2026-12-12): Henry looked at the build of D50 to D52 and was not satisfied. An independent review found nine faults; this entry has the three of Settings. In Settings, "House Rules" was the sidebar section, its first page, the title of that page and the switch on it, and it was also the name of the separate window. Linear had two set-ups (the key on Tickets, and a workspace typed again on the House Rules page). GitHub had two sign-in checks with different words ("gh not found" and "GitHub CLI not found") and different folders for `gh`. The switch of the pull request notice was not on the Notifications page. Some texts said "function", "there" and "Auto-merge".
- Options for the names: 1, keep them and change only the page title. 2, "House Rules" for the feature only, the pages Schedule, Auto Approve and Auto Merge, and the window "Pull Requests". 3, one more bar word for the window.
- Choice: 2 (Henry approved the names). This amends D52: "House Rules" stays the name of the feature (the Settings section, the switch, the status row), and D52's "the Settings section and page, the window" no longer holds for the page and the window. The first page is Schedule (SET-1) and the window is the Pull Requests window (WIN-1). The section of the session window stays "Pull requests".
- Linear: the group "Linear keys in My PRs" is on the Tickets page, under the Linear row, only while House Rules is on. The workspace of a connected Linear key is the workspace of the links, and the Workspace row shows only with no connected key (SET-9). `LinearKeys.workspace` has the rule, and Rounds gives the workspace to House Rules.
- Notices: "Notify about changes" is on the Notifications page, in the group "Pull requests", only while House Rules is on (NTF-1).
- GitHub: the smallest change. `GitHubState` owns the words of a gh problem, the fix commands and the search for `gh` (the Homebrew folders, `~/.local/bin`, then PATH), and the Tickets page and the hover card of Rounds use them (GH-2). Not done: one shared source of the sign-in state. The two checks stay, because the ticket check runs under the organization rules and House Rules does not use them (Rounds spec 8); "Offline" on Tickets and "gh error" in House Rules can still differ.
- Words: Auto Approve and Auto Merge are the two rules of House Rules, with capitals and no hyphen. "Start" is named with its place, the foot of the session window.
- Kept, as in D52: every code name, `autoGitEnabled`, `config.json` with `linear_workspace` and `linear_team_keys`, the user default `notify`, the record, the raw values of the pages and the scene `settings-house-rules`. No setting and no record moves.
- New for checks: `--demo-house-rules` turns House Rules on in a scene of Rounds, for the Tickets and Notifications pages (WIN-4).
- Check: the build and the tests pass. Read in demo captures (light, 700 x 900): `settings-house-rules`, `settings-auto-approve`, `settings-auto-merge`, `settings-general`, and `settings-tickets` and `settings-notifications` with and without `--demo-house-rules`. Not checked: a live pass, and the Workspace row with a real `config.json`.

## D55: One row for a pull request, a dry run in Activity, one meaning for a symbol

- Question (2026-12-12): a review of the build found that one thing showed in two ways. A pull request had two row designs: a small mark and "25 min ago" in the session window, a larger mark and "25m" in My PRs. A dry run was on two pages: the Dry Run page, and Activity under the scope Dry Runs (it is saved as a pass). `chart.bar` was the Merged page and the History page of Rounds Settings, and `clock` was the Activity page and the Aged tile. The texts said "function", "Auto approve" and "auto-merge" for the two rules.
- The row. Options: 1, one row view for both windows. 2, shared parts. Choice: 2. The session window row keeps the grid of a session row (the mark in the dot column, the pull request symbol in the icon column) and has no list state for row buttons, so one view needs a rewrite of the list. The mark (`RowMarkView`), the text (`PRRowText`: title, subtitle, chips) and the time (`PRRowTime`) are one view each, and both rows use them. The mark has the size of My PRs (caption, semibold) in both places. The age of a PR has the format of a session row, because Rounds is the host and the session window has sessions and pull requests in one list. The format was written out in two files, with no function; it is now `RowAge` in `RoundsUI`, the lowest target that `Rounds` and `AutoGit` both import, and `RowTime.ageText` in `AutoGitCore` is gone. The session window row does not show the approvals and the Linear keys.
- The dry run. The window has three pages: My PRs, Activity, Merged (Command-1 to Command-3). The dry run of this launch is the first section of Activity: "Dry run", then "Dry run · <when it ended>". The sections of the Dry Run page are its fold lines, with their counts; "would merge" and "would approve" are open at first, and a rule that is off keeps its link at the end of its line. The note of the page is the footnote of the section. A new dry run is a new section, so it shows unfolded.
- The scope control. Options: 1, no scope: live passes and dry runs in one list. 2, keep Live and Dry Runs; the dry run of this launch is the first section of both, and Dry Runs lists the earlier ones without it. Choice: 2. In one list a "would approve" row of an earlier dry run has the mark of a real approval, and the user must not read one as the other. With 2 the Dry Run button always shows its result where the user is, and one dry run shows one time. After a new launch the last dry run is the first of the earlier ones.
- The Dry Run button of Activity is an icon (the eye that the page had), as Refresh is on My PRs and Merged: the text "Dry Run" beside the segment "Dry Runs" read as one control. Its help text says what it does.
- Symbols: Activity is `list.bullet.rectangle` and Merged is `arrow.triangle.merge`, in the sidebar and in the empty states. `eye` is the dry run only.
- Words: the user-facing word for Auto Approve and Auto Merge is "rule" (GLOSSARY.md), and the two names have capitals and no hyphen: "Auto Approve is off", "[rule off]", "Would merge, rule off", "No Auto Merge into main". The last one is a reason text that the record keeps: a record from before this change says "no auto-merge into main", and both have the grey tone. Code names and comments keep "function" where no user reads them.
- Not in this change: the texts of `Sources/AutoGit/SettingsView.swift` (another part of the same work), and the approvals and Linear keys in the session window row.
- Check: the tests pass. Demo captures of `window-prs` (light, dark), `my-prs` (880 and 700 pt wide), `activity`, `dry-run` and `merged` were read: the time column of My PRs is wider, and the approvals and the Linear key stay right-aligned under it.

## D56: A local command after a merge, a block or a failed merge

- Question (2026-12-14): the user wants another tool (a chat, a mail, an agent) to know when House Rules merges a PR, when an approved PR of the user is blocked, and when a merge fails. The notice of NTF-1 shows only on this Mac, as one summary, and no other tool can read it.
- Options: 1, a local command that House Rules runs after each event. 2, a webhook: an HTTP POST to a URL in `config.json`. 3, more text in the notice of NTF-1.
- Choice: 1 (the owner decided, 2026-12-14). The user's own program sends the message, so House Rules has no HTTP client, no URL or token in `config.json` and no body format for each service, and it opens no new network connection. A webhook can be such a program. The rules are EVT-1 to EVT-8.
- No shell: the program and its arguments run as a list. The title, the branch and the body of a PR are text that other people write; through a shell, such text could run as a command.
- Placeholders only for fixed values: `{recipient}` (from the user's config), `{kind}`, `{repo}` and `{number}` (fixed formats). The title and other free text go only in the payload, so no argument has text that a PR author wrote.
- The payload on stdin: one JSON object, with each key always present, has no argument length limit and needs no quoting. Stdin is a temporary file, not a pipe, so a program that exits before it reads the payload cannot stop the app with SIGPIPE. `schema_version` lets the format change later.
- Once per state, in the record (`event_states`, schema version 5): a pass runs every 10 min, and a blocked PR stays blocked for many passes, so without a stored state each pass would send it again; in the record, a new launch does not send it again. The state has the head commit and the reason names without counts: a new push sends again, a smaller count of review threads does not.
- The `merged` row is final: a fetch that started before the merge can still list the PR as open and blocked, and a `blocked` event after `merged` would be wrong.
- Retries: an event is sent only when the program exits with 0, so a program that failed gets another try. The tries go with the passes (after each pass and each Merge… of My PRs), so House Rules has no timer of its own. After 5 tries it stops, so a broken command does not run forever; the log and the record keep the error. A program that stops after 30 s does not hold the events after it. A known limit: a program that delivers the message and then exits with an error, or an app that stops between the exit and the write to the record, sends that event again; the receiver must accept a repeat.
- The reasons that do not send (EVT-5): draft (the author keeps it a draft on purpose), a base that Auto Merge does not merge into and not approved (the PR is not in scope), a missing required label (the label is the user's choice to auto merge a PR, so no label means "not for Auto Merge"), CI running and a merge state not known yet (GitHub is not done; the stored state stays, so a block that comes back after a rerun is not sent again).
- Not done: Settings rows for the command (it is set in `config.json` only), an event for Auto Approve, and a title placeholder.
- Check: `Tests/AutoGitCoreTests/EventsTests.swift` covers the event of each reason, the once-per-state rule in the record, the routes, the placeholders, a real program that gets the payload on stdin and one that fails, and the config. Not checked: a live pass.

## D57: A required label for one base branch

- Question (2026-12-15): the user wants Auto Merge to merge into `staging` only after an agent adds the label `merge-now` (after the user's yes), while `dev` and `develop` merge on approval alone. `merge.require_label` applies to each base.
- Options: 1, an object `merge.require_label_by_base` from a base to a label. 2, a list of `{base, label}` objects, as `events.routes`. 3, a base list next to `require_label`, so one label for some bases.
- Choice: 1. One base needs at most one label, and an object says that in its shape: a base cannot have two entries. Option 3 cannot give two bases two labels.
- With `require_label` set too, a PR into that base needs both labels. When the two are the same label, the reason shows once.
- Events (EVT-5): a missing label of the base is an expected wait, so it is never a reason of `blocked` and never in the stored state. It does not clear the stored state as the global label does: a PR into `staging` is in scope for Auto Merge, so a conflict on it still sends `blocked`, and the label added later sends nothing new.
- A key must be exactly one of `merge.bases`, at load and at each save (the owner decided, 2026-12-15). Without the check, a typo or another case (`Staging`) dropped the rule with no error, and `staging` merged without the label. Settings refuses to remove a base that the key names, with the error under Base branches, so it never writes a file that does not load.
- Settings (the owner asked, 2026-12-15): Base branches is a table with the columns Branch and Label, and the label is edited in the row of its base, as the other text fields (SET-6). A first build had a separate group of "Label for <base>" rows; the owner rejected it, because its header read as one more row and the rows repeated the base list. Removing a base with a label stays refused, not a silent clear: a clear would let the base merge without the label after the user adds it back.

## D58: The rules are in the Rounds settings

- Question (2026-12-15): House Rules kept its rules in `~/.config/auto-git/config.json`, a file from the time when Auto Git was a separate tool (D49). Rounds keeps all its other settings in its user defaults. Where do the rules go?
- Options: 1, keep the JSON file. 2, the Rounds settings (a plist, key `houseRules` in the domain `com.henryqw.rounds`), with a one-time import of the JSON file. 3, the Rounds settings with no import.
- Choice: 2 (the owner decided, 2026-12-15: "an extra json file is not the simplest solution for native macos app"). The value is a dictionary with the schema of the file, so the code that reads the sections stays and a user of Auto Git keeps the rules.
- The import runs only when the settings have no `houseRules`, then the file is never read again. Rounds does not delete the file. A file that is not valid imports nothing and shows `Cannot read <path>: <reason>`; a JSON `null` counts as not valid, because a plist cannot keep it.
- No file and no settings read as the defaults, with no error. The old "does not exist" error goes away.
- Changes without Settings: `rules=$(plutil -convert xml1 -o - rules.json) && defaults write com.henryqw.rounds houseRules "$rules"` writes the rules, and writes nothing when the conversion fails, and `defaults export com.henryqw.rounds - | plutil -extract houseRules json -o - -` reads them (probed on a scratch domain). `defaults import` replaces every Rounds setting, so the docs warn against it. Rounds reads the settings at each check, so a change applies with no restart.
- The rules are SET-2.

## D59: One list of merge branches, each with its label

- Question (2026-12-15): D57 kept the label of a base in `merge.require_label_by_base`, next to `merge.bases`. A label for a base that was not in `merge.bases` made the settings not valid, so every pass failed for 2 hours on a real Mac. The owner decided: "merge.bases with merge.label setting merged into one section, so it is per branch".
- Options: 1, keep D57 and drop at load a label whose base is not merged. 2, one list of bases, each with its label.
- Choice: 2, `merge.branches`, a list of objects in the user's order: `[{"base": "dev"}, {"base": "staging", "label": "merge-now"}]`, with `label` only when it is not empty (MRG-1a). A list keeps the user's order and holds well in a plist and in `defaults`. Each entry has its own label, so a label for a base that Auto Merge does not merge into cannot be written. This replaces the object of D57, and its check that each key is one of `merge.bases` goes away. `merge.require_label` stays as it is.
- Removing a base in Settings removes its label (D57 refused the remove). The base comes back with no label, the Label cell shows "No label", and the note under Base branches is orange for a protected base, so the user sees the change. Undo brings the base back with its label.
- Old settings change when Rounds reads them, from the stored value, the import and a `defaults write` alike, and Rounds stores the result one time (MRG-1b). The change does not validate, so settings that loaded before still load.
- A rule that can be stricter is made stricter at each read, never looser, and it never fails a pass (the verifier found looser paths in hand-written `branches`). Base names compare trimmed and without case, and the entries of one base become one: a label on any of them is required. A base with two different labels is removed, so only that base stops merging. A label whose base is not merged (the case that failed the passes) is removed: Auto Merge did not merge into that base, so no merge changes. Each removal writes a warning to the system log. With `branches` and the old `require_label_by_base` both present, the old labels go into `branches` by the same rules. Only settings that cannot be read still fail closed.
- Check: `Tests/AutoGitCoreTests/ConfigTests.swift` covers the old shapes, the one-time store, the import, a removed label, one in another case, two entries of one base, two labels, a mixed shape, an empty label, and a save and a load of `branches`. `RulesTests` covers that none of these merges with a looser rule.

## D60: Tag colours for base branches and labels

- Question (2026-12-15): in Settings, Base branches showed each branch and label as plain text, so the rows were hard to tell apart. The owner asked: "for branch and labels, i think we can use colors, and for labels we can use native macos labels with color dots but as pills with text".
- Choice: each name gets one of the seven Finder tag colours, from the sum of its Unicode scalars, so a name has the same colour at each launch with no new setting. The Branch cell shows `arrow.triangle.branch` in that colour; a label shows as a capsule with a dot, as a Finder tag. The text field stays under the tag, so a click, Tab, Return and VoiceOver work as before (MRG-1a).
- Contrast (the verifier measured, 2026-12-15): the plain system yellow symbol was 1.27:1 on a light row, and white label text on a white 20 % capsule in a selected row was 3.79:1 (light) and 4.25:1 (dark). The symbol now uses `Color.readable` with a larger light step (4.0:1 measured for yellow), and the tag is opaque with the label colour in each row (8.4:1 or more), because white on the native orange, yellow or green accent selection is under 4.5:1. `main` and `master` share orange; a repository seldom has both, and the other common bases (`dev`, `develop`, `staging`, `production`) each have their own colour.
- This adds a colour role, Identity, to the design language, and the one capsule in it. A stored colour for each name was not added: nothing yet needs a colour that the user picks, and two names can share a colour.
- Check: `Tests/RoundsAppTests/BaseBranchesTagTests.swift` fixes the colour of four names; with `ROUNDS_RENDER_DIR` set, it draws the table in light, dark and with a selected row.

## D61: The Workflow page shows and edits the notices to Orca bots

- Question (2026-12-18): every event notice of 2026-12-18 failed (`consumer_fenced`), and no part of the app showed it. The routes were set with `defaults write` only, and a notice with no more tries was in the log and the record only.
- Cause of the failures: an agent terminal started Rounds, so the app had 16 `ORCA_*` variables, and Orca refuses a send from inside an agent session. The program now runs with no `ORCA_*` variable (EVT-1).
- Options for the place of the rows: 1, a section on the Notifications page. 2, a table on Auto Merge. 3, a new page, Workflow, in the House Rules section after Auto Merge.
- Choice: 3 (the owner decided, 2026-12-18). The notices are a part of House Rules, not of the Rounds notifications, and a page has room for a status line in each row.
- A notice that waits for Orca uses no try and has no age limit (the owner decided, 2026-12-18): with Orca's program as the command, a sweep runs `orca status --json` first, and Orca not running stops it. A known limit: a notice can wait for a long time, and the receiver must accept an old notice.
- The recipient comes from the routes at send time, so a new bot or a route turned off applies to the notices not sent yet. A new bot and Send Again give the notices of the route their tries back.
- A route has `enabled` and `events`. An off route takes its PRs, so no later route gets them, and its PRs get no notice. Old routes read as on, with all kinds.
- Send Test sends a notice of kind `test` with `--type handoff` (the owner decided, 2026-12-18), with no record row, so the receiving bot answers it as a test. Its result shows only for this session.
- The status line needs no schema change: it comes from the rows of `event_states`.
- Not done: a row for `command`, other targets than Orca, and a check that a bot named in a route exists before a notice.
- Check: `Tests/AutoGitCoreTests/EventsTests.swift` covers the environment, Orca's status and bot list, the route keys, the status lines, Send Again and the save of the routes. Not checked: a real delivery to Orca.

## D62: A notice with no more tries is a failure of Last Call

- Question (2026-12-18): after 5 failed tries a notice stops, and only the log, the record and the status line of Settings show it. The user does not open Settings for a notice that did not go, and a bot that is not told does not act.
- Options: 1, the status line of Settings only. 2, a row of Last Call and a red pill. 3, a macOS notification.
- Choice: 2 (the owner decided, 2026-12-18). Last Call is the one place for "something needs you" (D51), and red is a failure (DESIGN.md). Option 3 shows once and is gone.
- A notice that waits for Orca is not a failure: it uses no try (D61), so it never comes here.
- Dismiss hides the row and its count only; the record and Settings keep the failure. The dismissal is for the PR and its state, so a new state that fails shows again, and a dismissal goes when its notice is no longer failed, so the stored list does not grow.
- Check: `Tests/AutoGitCoreTests/EventsTests.swift` covers the failed list, the order and Dismiss. Not checked: the session window with a real failure.

## D63: An outdated review thread does not block a merge

- Question (2026-12-22): an approved, green PR did not merge, because of one unresolved review thread that GitHub marks outdated.
- Choice: an outdated thread does not count as unresolved (MRG-1). The code that it is about changed after the comment, and GitHub itself called the PR CLEAN. The details panel uses the same rule (PRS-9).
- A branch that requires conversation resolution still blocks, through the merge state BLOCKED.
- No setting was added.
- Check: `Tests/AutoGitCoreTests/GitHubDataTests.swift` covers an outdated thread, a current thread and a mix of them; `Tests/AutoGitCoreTests/PRDetailsTests.swift` covers the count of the details panel.

## D64: A reviewer bot in place of the approval

- Question (2026-12-22): Auto Approve approves a teammate's PR that no one read. How can House Rules give these PRs to an Orca bot that reviews them?
- Options: 1, a route kind `review` on the Workflow page. 2, a setting of Auto Approve, `approve.reviewer`, that replaces the approval. 3, an approval and a review for the same PR.
- Choice: 2. The rules of Auto Approve select the PRs, so the bot belongs to that rule. A route selects PRs by owner and is for the user's own PRs. With 3, the approval is on the PR before the review.
- With no reviewer, nothing changes: the plan, the GraphQL call, the `gh` arguments and the events are the ones from before.
- Skip paths does not skip with a reviewer: its findings are the reasons of the review, so the bot knows the files with a risk. The other rules still skip.
- One review for each head commit and base branch, in the record (`event_states`), as for the other events (EVT-6). The notice goes to the record before the action row, so a crash between the two loses a row and does not ask twice.
- The bot reviews with the user's login, so only a marker in the body, `<!-- previewer -->`, tells its change request from one of the user (GH-7). The second search reads `latestOpinionatedReviews`. `latestReviews` drops a review that was requested again, and shows a later comment in place of the change request (probed on two public repos, 2026-12-22).
- The user's own PR is never asked. The record has one notice for each PR, so a review would replace the blocked notice.
- `--chat new` is added at the send and is not in the command: only a review needs a chat of its own, and a stored command does not change.
- The schema version stays 5, so a rollback to the Rounds before this one opens the record. That Rounds stops at an unknown action kind and at an unknown payload, so the record keeps a review as a skip with a reviewer, and its event with the payload kind `test`, which that Rounds never sends. It shows the reviews as skips. It does not know the setting, so it approves the PRs again: turn Auto Approve off before a rollback.
- A pass reads the settings again before each approval, because a pass takes minutes and the user can set a reviewer in that time. A refused PR is an error row, as for a pass that the user turned off (GEN-2).
- A review with a try that a pass does not want is held, not deleted, so it never gets more than 5 tries for one state. The hold is a value of the column `kind`, which an older Rounds does not read, so the schema version stays 5.
- `EventSweep` and `Pass.run` in `AutoGitCore` have the send and the queue, so tests run them with a real record. The app gives them the settings, Orca, `gh`, the command and the log.
- Known limits: sent rows go after 90 days, so a PR on hold at one commit for longer can be asked one more time after a launch. `Rounds --house-rules-dry-run` does not read the record, so it can show a PR that was asked already.
- Check: `Tests/AutoGitCoreTests` covers the plan, the searches, the payload, the arguments, the recipient, the record, the pass, the sweep and the texts. `Tests/RoundsAppTests/WorkflowTests.swift` covers the setting. Not checked: a live pass with a real bot.

## D65: Auto Approve looks only at new PRs

- Question (2026-12-17): Auto Approve approved each open PR that passed its rules, also a PR that was open for a long time.
- Choice (the owner decided, 2026-12-17): only PRs created in the last 72 hours, in the search on GitHub (GH-8). No setting was added.
- The limit is in both searches (D64), so a PR that the reviewer sent back does not come back to it after 72 hours.
- Check: `Tests/AutoGitCoreTests/GitHubDataTests.swift` covers the cutoff of both searches.

## D66: Reasons wrap, no +N

- Question (2026-12-17): Henry (Item 180) could not read the reasons of a PR row without a hover on "+2".
- Choice: the chips follow the subtitle when the subtitle and all chips fit on one line. Else the subtitle keeps its line and the chips wrap onto the lines under it, each in full (MRG-3, LST-4). This replaces the "+N" fold of D30. A chip wider than the row is cut, and its tooltip has the full text. The change is in `PRRowText`, so My PRs, Activity and the session window of Rounds change together (D55). The wrap uses the `Flow` layout of the details panel (PRS-9).
- Rejected: one line of text with the reasons joined by " · " (it cuts the later reasons again); a setting (the user cannot make a better choice than the wrap).

## D67: Pause automatic staging merges

- The owner chose the staging-only Pause and Resume row in Item 158. Keep staging configured and retain both optional label rules. The saved pause applies until Resume Staging.
- Recheck the saved settings before each automatic write into `staging` (MRG-5). The command may finish if Rounds has already launched its process.

## D68: A repository list for Auto Approve

- Question (2026-12-23): Auto Approve had limits for author, owner and base, but not for the repository. The reviewer bot got PRs of a repository that it cannot review, and each one became a hold that asks the owner.
- Choice (the owner decided, 2026-12-23): a list "Repositories" (`approve.repos`, SET-12) of `owner/name` and `owner/*`, with the matcher of the event routes. A PR outside the list is skipped. It never falls back to the approval.
- Empty means every repository, so an update changes nothing.
- The check is in Rounds, not in the search on GitHub, so Activity and Dry Run show the skipped PRs with the reason. It runs again before each approval and each send of a review notice, so a notice that waits is not sent after its repository goes out of the list.
- Check: `Tests/AutoGitCoreTests` covers the match, the plan with and without a reviewer, a change during a pass, the queue with a new try, and the load and save.

## D69: One window with one sidebar, and Auto Review

- Question (2026-12-23): the owner asked for one main window beside the pill. Rounds had two: Rounds Settings, and the Pull Requests window. Which layout holds the pages of both?
- Options: A, one sidebar with every page in the sections Pull requests, Settings and House Rules. B, a switch "Pull Requests / Settings" at the top of the sidebar, which changes the list under it.
- Choice (the owner decided, 2026-12-23): A. My PRs is always one click away with its count, and the state of House Rules shows on every page. Rejected: B, because it is two windows in one frame, and the user must know which side a page is on.
- This replaces the window of D15 and the two windows of D50. The colour roles of D15 and the shared looks of D50 (`RoundsUI`) stay. It also changes D53 (the state shows in two places: the sidebar head and the session window) and D54 (no window has the name Pull Requests).
- Cost: the sidebar is long. It needs 780 pt of height to show each row, so the first size is 960 x 780, and it scrolls in a lower window. The foot of the sidebar (the version, Check for Updates…, Report a Bug, the author line) is now on the General page.
- The session window stays open only while a settings page shows, not while the window is open: a user can keep My PRs open all day.
- Each page change runs the clean-up of a closed window, so a typed key does not stay in memory and the shortcut recorder does not stay on.
- The new window has a new frame, so the size and place of the two old windows are not used.
- Merged and Auto Merge keep the same symbol, now in one sidebar: they mean the same action, and the sections tell them apart.
- Auto Review: the rule and its page had the name Auto Approve. The page can ask a bot to review in place of the approval (D64), so the old name was wrong for half of it. The picker "When a PR passes the rules" has Approve It and Ask a Bot to Review It (SET-11).
- No bot picked is the saved value `bot:` in `approve.reviewer`, a recipient with no name. An empty value means "approve", so it cannot also mean "no bot yet": a pass would approve each PR before the user picks a bot.
- No migration: the keys `approve.*`, the page value `auto-approve` and the scene `settings-auto-approve` keep their names, and an empty or named reviewer works as before.
- Known limit: a Rounds with D64 but without this change reads `bot:` as a bot. It approves nothing, but it can show failed notices to "bot:". An older Rounds does not know the reviewer and approves.

## D70: A notice for each merge conflict and CI failure

- Question (2026-12-23): `blocked` told a bot only about an approved PR in the scope of Auto Merge, and only with Auto Merge on. A merge conflict or failing CI on another open PR of the user told nobody. Which PRs send it?
- Choice (the owner decided, 2026-12-23): a bot hears of each merge conflict and each CI failure on the user's own open PRs that are not drafts, whatever the approval, the base or the labels, also with Auto Merge off. The other reasons of EVT-5 still need a PR for Auto Merge.
- The wait stays, now for each PR: while CI runs or the merge state is not known, nothing is sent and the stored state stays. Without it, a rerun of CI after a notice for a conflict and failing CI makes a state with the conflict only, and the bot gets two more notices for no news.
- Cost: a conflict is told only after CI ends, so a check that never ends delays its notice with no limit.
- The approval is not in the state, so an approval alone sends nothing. A change in the set of reasons is a new notice: after the approval, unresolved review threads can join failing CI.
- A PR with no fault now clears its stored state, so the same fault later sends again.
- The passes must be started (JOB-1): with House Rules stopped, no pass looks at the PRs and no notice goes out.
- This replaces the part of D56 that sends `blocked` only for an approved PR, and its rule that a PR out of the scope of Auto Merge sends nothing. It also changes D57: a missing required label no longer clears the stored state of a conflict or a CI failure. The rest of D56 stays: the draft, the command, the record and the tries.
- Check: `Tests/AutoGitCoreTests/EventsTests.swift` covers each way to be out of the scope of Auto Merge, the draft, the wait, a rerun, an approval after a notice and a fault on a later commit. Not checked: a live pass.

## D71: Stop and a changed rule hold for a pass that runs

- Question (2026-12-25): an audit found that Stop, and Auto Merge turned off, did not stop the merges that a running pass had planned. Only a merge into `staging` was checked again (D67), and an approval still went out after its author was taken out of the list.
- Choice (the owner asked for the fix, 2026-12-25): one check before each approval, review and merge (JOB-8). An action that must not start is a skip with a reason. It was an error for an approval, and that gave a notice "1 error" for what the user did.
- A merge is checked with the rules of MRG-1, so Pause Staging still leaves the merges into `dev`. For Auto Review, any changed setting ends the approvals and reviews that are left: the search on GitHub applies Authors and Owners, and a pass reads the bodies and the files only when its settings need them. The next pass, at most one interval later, uses the new settings.
- After Stop, a review that waits stays in the record, because it stands for an approval. The notices `merged`, `merge_failed` and `blocked` that are in the record still go, because they tell what happened.
- Check: `Tests/AutoGitCoreTests/EventSweepTests.swift` stops a pass in its fetch and in its writes, and changes each kind of rule. Not checked: a live pass.

## D72: A review request starts a review

- Question (2026-12-30): some teammates want a review only when they ask for it. Auto Review sent each PR of an author to the bot, or none. How does a request on GitHub start a review?
- Choice (the owner decided, 2026-12-30): a second list, `approve.request_authors`, empty by default. A PR of these authors goes to the bot only when it asks the user by name. Each request sends one review, also a second request at the same commit.
- A request to a team does not count, because the user is in many teams and did not get those requests by name.
- A request starts nothing while the approval of the user stands, when the PR has enough approvals, or when the user, not the bot, asked for changes. A review of the user that is not submitted, and a request with no known time, also stop it: Rounds then sends nothing in place of a guess.
- An author can be on both lists. The rule for each commit stays as it is, and only a request after a review adds one.
- The key of a request is its time. It is in the state of the one row of the PR, so there is no new schema version, and in the message as `requested_at`. The key is absent with no request, so the message of each other review stays the same byte for byte.
- A request never gives an approval. With no bot, the search does not run and the list has no effect.
- The limit of 72 hours (D65) stays, counted from the creation of the PR. Cost: a request on an older PR starts nothing.
- A request that waits for CI shows in the newest pass of Activity, because a user who was asked must see that the review did not start.
- Rejected: the head commit in the key of a request (a push would send the same request again); a call for each PR (the search returns the time).
- The bot must know `requested_at` before the list has an entry, or it can refuse the second review of a commit.
- Not in this change: a control in Settings for the list, and a chart of the flow.
- Check: `Tests/AutoGitCoreTests` covers the search, the reply, the plan, the queue over many passes and a restart, the message, the settings and Activity. The query ran one time on GitHub, read-only. Not checked: a live pass and a real bot.

## D73: A flow chart at the top of the page of a rule

- Question (2026-12-30): how can the page of a rule show what the rule does with the current settings?
- Choice: the owner picked one of the mockups: "i like direction 2, but we need clear arrows for directions, if not subtle animations". Direction 2 is a line of coloured tiles, one for each check, with the outcomes under it. The arrows are static. Each connection has one arrowhead, at the part that it leads to. There is no animation, because the arrows show the direction and principle 3 of the design language keeps the page quiet.
- `MergeCheck.blocks(for:)` lists what each check of Auto Merge can give, and `FlowChart.workflow` lists the checks of a notice. Both are written by hand beside the rules, so tests compare them with the rules. `MergeBlock.check` is a switch with no default, so a new block without a check does not compile. The tone of a reason gives the outcome, as in My PRs.
- A reader of the mockup took "Paused" for the condition to pass, so the staging check says "Not staging".
- Check: `Tests/RoundsAppTests/FlowChartTests.swift` compares the chart with the rules of the pass over many settings and PRs. It failed when a rule was changed and the chart was not. (The charts and this file are gone, see D78 to D80.)

## D74: The list Authors on request and the chart of Auto Review

- Question (2026-12-30): how does the user edit the authors on request (D72), and how does the page Auto Review show the two ways that a PR comes in?
- Choice: a list under Authors, and a chart as in D73 with two starts and two ends. The list always shows. With "Approve It" it is dimmed and says that it has no effect.
- The end that is not picked stays in the chart, dashed, so the user sees that Auto Review approves a PR or asks a bot, and never both.
- Risk paths comes after Review, because a pass uses the paths only in a review that it sends. It says "Flagged": it stops no PR.
- Approval names five reasons, because a review that is not submitted and a request with no known time also stop a PR.
- "Skipped" points to a dry run, because Activity shows a pass that did nothing without the reasons.
- A remove in a list, and of an owner on Workflow, saves without the check of the other entries (SET-5). Before, two entries that were not valid kept each other in the settings.
- The checks of Auto Review are written by hand. The tests run `Pass.plan` over many settings and PRs, and fail on a reason that no check names, on another order, and on an end that the pass does not reach. They failed when the order of two rules, a reason or the limit of 72 hours was changed and the chart was not.
- Not checked: a live pass and a real bot.

## D75: Activity by day

- Question (2026-12-30): Activity had one section for each pass. The user must read many passes to see what failed, what waits and what is new. What is the order of the page?
- Choice (the owner decided from mockups, 2026-12-30): day by day. The page shows 7 days: what failed and is still open, the reviews that wait for CI, what is new since the last visit, then each day. The passes and the skipped PRs are behind lines that open.
- The visit time moves when the page closes, and it is the time of the last good load, which is what the user saw. A return within 10 minutes keeps the visit, so a short look at another page does not clear what is new. Cost: after a restart of the app the 10 minutes do not count.
- A failure stays in Failed until the record shows that it is over: a later live try of the same rule on the PR, or the end of the PR. The page says how it ended only when the record shows it. Rejected: a pass that does not list the PR as a proof, because a teammate's PR also leaves the search 72 hours after it was created. Cost: an approval that failed stays in Failed when the teammate's PR closes, because the record does not know that.
- Failed shows at most 100 PRs with an open failure and says when there are more, because the page reads the later passes of each one.
- The page is one list view with My PRs, with a second look, so search, selection, keys and menus stay the same. The reads and the build run off the main thread, on a connection of their own.
- This replaces the sections for each pass, their count chips and the groups of passes with nothing to do (D23), and the place of the review requests that wait (D72).
- Rejected: one section for each PR, and a list view only for Activity.
- Check: `Tests/AutoGitCoreTests/ActivityFeedTests.swift` covers the groups and the search, and `Tests/RoundsAppTests/ActivityTests.swift` the visit, the loads and Send Again. Not checked: the page in the installed app with a real record.

## D76: The top bar has its background

- Question (2026-12-30): the text of a page that scrolled showed through the title, the subtitle and the controls of the top bar. WIN-5 hid the toolbar background, because it started 5 pt left of the sidebar edge.
- Choice: the native background with a hard scroll edge on each page that is scrolled. At rest the page has the automatic edge, because the hard edge draws a line under the bar also with nothing behind it. The step is not there in a window that draws as active on macOS 27.0 (light and dark, 2 px for each point).
- Rejected: a hard scroll edge with the hidden background (the system draws nothing), the automatic edge (the text under the subtitle stays legible), and a background of our own.
- Check: pictures of each page. A test cannot see this without a compare of pictures, because the system draws the edge.

## D77: My PRs and Activity have one look

- Question (2026-12-30): the two pages showed the same state in two ways. "CI running" was a blue chip on My PRs and yellow words on Activity, and failing CI was a red cross on one page and a yellow hourglass on the other. The headings, the rows, the type sizes and the edges were different too. What is the one look?
- Choice (the owner picked it from pictures, 2026-12-30): one row and one section heading for both pages. The row is the airy row of Activity (D75): the state in words first, then one grey line. The headings, the type sizes and the edges are those of the root `DESIGN.md`. The headings are the small section labels, as on Merged, and they fold on both pages.
- One state has one colour, one symbol and the same words. Yellow means "waits" on both pages: CI running, needs approval, blocked by branch protection, merge state not known yet. "No checks" is grey on every row, because no check runs. Blue is only for what runs now: an action of the user, or a check in the open details.
- The order of the reasons stays as it was before (MRG-3). It came from the colours, and the merge rules and the notices read the same list, so the order now has its own rank.
- Two texts changed, because a reader of the pictures did not understand them: "Reviews waiting for CI to pass" (the group also has PRs with failing CI), and "A later pass tries again if the rules allow it." on a merge or an approval that failed. Rejected: "The next pass tries again.", because the next pass can be offline, or the PR or a setting can change before it.
- What stays different: the sections (who acts, or the day), the time (age, or time of day), the grey line (base, or author), the toolbar and the content of the open details. The two pages answer different questions. The session window keeps its small marks and chips, because it is a dense list (D55, D69).
- This replaces the two looks of D75, the grey "waits" and the chips of My PRs (D26, D30, D41, D66), and the buttons over the text (D27).
- The two design files disagreed. The root file won on the headings, the time and the gaps, and it now has the yellow and the darker grey of `docs/auto-git/design.md`.
- Rejected: larger headings (title 3) on both pages. They are easier to find, but the root file asks for the small label and Merged has it. Rejected: three lines of text in each row, because about a third fewer rows of Activity fit.

## D78: The Auto Review page is the rule in five steps

- Question (2026-12-31): the Auto Review page was 2.7 times as high as its window: a chart, and then seven lists. How can the page be short, and still show what the rule does?
- Choice (the owner picked it from mockups, 2026-12-31): no chart on this page. The rule is five steps (Who, Where, Skip if, When, Then), and each step holds its own settings and its outcomes. This replaces the chart of Auto Review in D74. Auto Merge and Workflow keep their charts.
- The lists of names are token fields (`NSTokenField`), because SwiftUI has none for a form. The saved list is the one source. A saved name and typed text have different types in the field, and a remove takes the name from the list as it is saved now, so a page that is not up to date never writes an old list.
- The editor of a token field has its own undo turned off. With it on, the first Command-Z brings back the token on the screen and not the saved name. So the page has its own step for typed text: the first Command-Z clears it, and only the next one takes back a name. Cost: Command-Z does not go letter by letter.
- AppKit takes a token out of the field for many reasons: Command-Delete, a drag, a cancelled input method, a letter over a selection. The first version saved each of them, and an empty Owners list then counted all. So a name is removed only by a delete that names it, and after each other change the field shows the saved list again.
- After each change of what the field shows (a delete, an edit that the field takes back, an Undo, a change from outside), the caret or the selection stays where the user was. When that place is gone, the caret goes to the end. Rejected: the start, because Forward Delete there removes the first name, and an empty Owners list then counts all.
- Edit > Delete looks the same to the field as an edit that puts in no text (dictation, an input method), so the field listens for the menu item (`NSMenu.willSendActionNotification`) and does not guess from the edit.
- Team keys on the Tickets page is the same field (the owner picked it from mockups, 2026-12-31).
- A duplicate shows its reason, and the caret stays in the typed text. Rejected: to select the name that is there (as in the mockup), because the next key would delete it.
- The paths stay a list, in a sheet, because 25 patterns do not fit the page.
- With "Approve It", the outcome of Who says "people not in Authors", because On request then has no effect.
- The order of the checks is not on the page: a reason is in the step of its setting.
- Check: `Tests/RoundsAppTests/AutoReviewPageTests.swift` compares the steps with `Pass.plan` and the search over many settings and PRs, and uses the page in a window that never shows. Not checked: VoiceOver by ear.

## D79: The Auto Merge page is the rule in four steps

- Question (2026-12-31): the Auto Merge page was 1.3 times as high as its window, and it showed the rule two times: a chart, then the settings. Does it get the design of Auto Review (D78)?
- Choice (the owner picked it from mockups, 2026-12-31): yes. The rule is four steps (Who, Where, When, Then), and each step holds its own settings and its outcomes. This replaces the chart of Auto Merge in D73 and the table of D59. Workflow keeps its chart until its own page changes.
- The base branches are a token field, and each base has its label on a line under the field, because a token holds only a name.
- A removed base loses its label, as before (D59). New: the page says so, and warns in orange when the base comes back with no label, because Auto Merge then merges into it without the user. Rejected: to give the label back, because the user removed it.
- "Command-Z brings back both" shows only while it is true. After another change, or while a field has typed text, Command-Z takes that back first.
- Undo and Redo take the focus out of a text field. With the focus there, the undo of the field ran after the undo of the saved change, and the field showed a label that was not saved. This holds on each House Rules page.
- The conditions with no setting ("Green CI: Always", "Also needed") are on the page, because the chart that showed them went.
- Check: `Tests/RoundsAppTests/AutoMergePageTests.swift` compares the steps with `MergeRules.blocks` over many settings and PRs, and uses the page in a window that never shows: remove, Undo, Redo, paste, a change from outside, typed text and a page change. Not checked: VoiceOver by ear.

## D80: The Workflow page is the rule in two steps

- Question (2026-12-31): the Workflow page showed its rule two times, as a chart and as a list of owners. Does it get the design of Auto Review (D78) and Auto Merge (D79)?
- Choice (the owner picked it from mockups, 2026-12-31): yes. The steps are When (the three events) and Tell (the owners, each with its bot). An arrow goes from Tell to each owner and its bot, in the colour of its state. This replaces the last chart of D73, so the code of the charts is gone, with Show Setting.
- The bot and the events of an owner are on its line. Edit… stays in the menu, also to rename the owner. The owners are not a token field, because each owner has a bot.
- The page says which PRs give a "Blocked" notice. `Events.tells` decides it for a pass and for the page, so the two cannot differ.
- A line changes its route by value, in the settings as stored now. When a change from outside changed that route, the click does nothing, so no route moves to another bot by its place in the list.
- A save keeps the keys of a route that House Rules does not know. Before, each save removed them.
- Check: `Tests/RoundsAppTests/WorkflowPageTests.swift` uses the page in a window that never shows, and compares the text on Blocked with `Events.changes`. Not checked: VoiceOver by ear.

## D81: Each name in a field has a cross

- Question (the owner, 2027-01-01): "the values entered should have a cross button to remove them easily". Delete alone is not easy to find. How does a token of `NSTokenField` get a cross?
- Choice: a button over the field at the end of each token. The token of the system has 16 pt of empty room there, so no field gets higher or wider. All that D78 says about the field stays. The place comes from the editor while the field edits, and else from the same text laid out in the same width.
- Rejected: another cell for the token, because the public API has none, and the field reads its names from its own cells. Rejected: an own control, because it must build the caret, the selection, drag, Cut, input methods and VoiceOver again.
- A cross holds its name and never its place. When the names change, each cross is a new one, so an old cross removes its own name or nothing.
- After a click, the first Command-Z brings back the name and not the typed text, because the click is the last thing that the user did. After Delete with typed text, the typed text still goes first (D78).
- The second click of a double click does nothing, because the next name is then under the pointer.
- The cross removes one of two equal names, and Delete removes both. An Undo of that is refused with an alert, as before, because a save takes no name two times.
- Check: `Tests/RoundsAppTests/NameCrossTests.swift` clicks each cross in a window that never shows. Not checked: a real pointer, VoiceOver by ear and a real input method.

## D82: Each settings page starts at the left, and a rule page grows to 960 pt

- D87 replaces this: all pages have the width of 960 pt in one form style, and `PageLayoutTests.swift` measures them. Each page still starts at the left.
- Question (2027-01-01): in a large window, each settings page was a form with rows of 684 pt in the middle, and its title moved when the page changed. How does a settings page use the width?
- Choice (the owner picked it from pictures, 2027-01-01): each page starts at the left. A page with a rule, name fields or a chart (Auto Review, Auto Merge, Workflow, Tickets, Notifications, History) has a card that grows to 960 pt. The other pages stay the native form of 684 pt. AI Quota keeps its width, and also starts at the left. Rejected: the card in the middle, and 1120 pt, which only moves the empty space into the card.
- The native grouped form stops at 684 pt and centres itself, and no public setting changes that. So the simple pages give the free width to the trailing margin, and the wide pages have a custom `FormStyle` (`WideFormStyle` in `RoundsUI`) with the look of the native form. Rejected: a maximum width on the form, because the scroll bar then moves into the page.
- Cost: outside the native form, a menu (the bot of an owner, the sound of a state) has the look of a button.
- Check: `Tests/RoundsAppTests/PageWidthTests.swift`. Not checked: VoiceOver by ear.

## D83: The bars of Merged are purple

- Question (2027-01-01): the bars of Merged had the accent colour, which means selection, and looks like the blue of "running". Which colour do they have?
- Choice (the owner picked it from pictures, 2027-01-01): the purple that means "merged" on the other pages (P4). A part week stays pale. The "N more" row and the repos that a filter leaves out stay grey.
- Cost: the bars do not follow the accent colour of the Mac.
- Check: `Tests/RoundsAppTests/MergedPageTests.swift`.

## D84: Keep Awake, Dark Screens and Organizations say their state first

- Question (2027-01-01): these pages started with settings, so the user did not see if the Mac stays awake, if the screens are dark or what a project can send. What comes first?
- Choice (the owner picked it from pictures, 2027-01-01): a card that says the state in words, with the button that changes it at the right. On Organizations, each card says which services are allowed, from the check that each send makes. "Local only" is now "Not allowed".
- The card is the form row of `CardHeading` with a mark and one grey line. No saved setting and no sending rule changes.
- Cost: the pages Keep Awake and Dark Screens are longer by one card. They fit in the default window.
- Check: `Tests/RoundsAppTests/StateFirstPagesTests.swift`. Not checked: the Tab order, and VoiceOver by ear.

## D85: An icon or a colour has one meaning on each page

- Question (2027-01-01): some signs had two meanings or two looks. The crossed eye was "Not looked at" and Dark Screens, the merge sign was "merged" and "ready to merge", a failure was red, orange or grey, and "gh not signed in" was red, orange or grey. Which sign keeps which meaning?
- Choice (the owner picked it from pictures, 2027-01-01): the table in `docs/auto-git/design.md` (principle 4). "Not looked at" is a search glass. A failure is a filled red triangle with its sentence, and "gh not signed in" and "gh not found" are orange. A PR that is ready, and "Would merge" in a dry run, has a green check. A step that is off has no dashed border, and the step that checks a PR is "Only if". A step of Notifications is green only when it works: Away is orange when each connected service is blocked or fails. A service is blocked while a folder rule is broken, while the organization rules are not loaded, or when no organization with a project allows it. A menu with no effect has 65 % opacity.
- Rejected: "CI" for the check step, because on Auto Merge it also checks the approval, the threads and a label. Dark ink for an open PR, because green is the colour that GitHub uses. 50 % opacity, because it is too pale to read.
- Not changed: green for House Rules between two passes, the grey "Not sent" of a review that a pass dropped, and the rules that play, send, review or merge.
- Check: `Tests/RoundsAppTests/NotificationsPageTests.swift`, `Tests/AutoGitCoreTests/PRListTests.swift`. Not checked: VoiceOver by ear.

## D86: Keep local always wins for a Git worktree

- Question (2027-01-01): a repository is in Keep local, but its linked worktree is in a folder that has a rule. Can the worktree send?
- Choice (the owner, 2027-01-01): "Keep local always wins". The worktree sends only when its repository has a rule of the same organization. When Rounds cannot prove the repository, the worktree stays local.
- Cost: a worktree of a submodule always stays local, also when one rule covers both folders. So does a worktree of a bare repository or of a repository with a separate Git folder, unless that Git folder is named `.git`. It could send before, and no setting brings it back. Rounds cannot prove the main checkout without the Git configuration, and it does not read that.
- Limit: when the Git folder of a bare repository or a separate Git folder is named `.git`, Git shows the folder that holds it as the main checkout, and Rounds uses that folder. So the worktree can send when that folder has the rule. A rule on the real checkout of a separate Git folder does not count.
- The line under Keep local says that the Git worktrees of a project go with it or stay local. The error of a move and the repair text of a broken rule name Keep Local as the way out.
- Check: `Tests/RoundsCoreTests/OrganizationBoundaryTests.swift` and `Tests/RoundsCoreTests/OrganizationPolicyTests.swift`. Not checked: a real privacy denial of macOS.

## D87: All pages have one layout

- Question (the owner, 2027-01-01): the widths and the gaps of the pages are not the same, and buttons, labels, texts and fields do not align.
- Choice: one layout for all 19 pages, in `PageLayout`. The left edge is the same, a card grows to 960 pt, and labels start and controls end 12 pt from the edges of the card. The title is at the top of the page content on each page, also on My PRs, Activity and Merged.
- Why 960 pt: the rules, the charts and the name fields need it, and a longer line puts a control too far from its name. Why 12 pt: it is the inset that the cards of AI Quota and the steps of a rule had.
- Rejected: 704 pt for all pages, because the rule pages and History lose their room. The full width for lists, because then a list and a settings page have two right edges. The native grouped form, because it cannot get wider than 704 pt and its distances cannot change.
- Added (2027-01-01, after a check of all pages): a control is in the middle of the name and its explanation, as on Sources and on the cards that say a state. Before, a switch and a button were on the first line on the other pages. A check box is at the left of its name, as in macOS, and a switch is at the right edge. Each note under a card has the info mark.
- Cost: `PageFormStyle` draws the cards in place of the system. Rounds must follow when macOS changes the look of its grouped form.
- Check: `Tests/RoundsAppTests/PageLayoutTests.swift` draws each page of the sidebar in two window sizes and measures the title, the width, the gaps, the edges and the middle of each control. A new page is in it with no change to the test.

## D88: The sidebar has one row for each subject, and House Rules is Automation

- Question (2027-01-01): the sidebar had 19 rows in four sections, so a page was hard to find. Which pages go together?
- Choice (the owner picked it from pictures, 2027-01-01): seven rows with no section titles. The pages of a subject are tabs under the title of the row. A click on a row opens its first tab. The state of a switch is a word in its tab.
- The name "House Rules" goes, because the user did not see what it does. The feature is Automation, and Rounds is the one that acts in a text about a PR. This replaces the name of D52 and the rule of D54 that no page has the name of the feature.
- Not changed: the saved page (each tab keeps the raw value of its old page), the saved keys, `--house-rules-dry-run`, and the two skip reasons "House Rules was stopped" and "House Rules was turned off" in the record. Activity shows these two with the new name, so old and new lines read the same.
- The block at the top of the sidebar goes. The state of Automation and its Start… or Stop button are one native item in the toolbar, at the leading edge on every page (the owner asked for the toolbar, 2027-01-01). Rejected from pictures: the state in the sidebar row, and the state over the tabs of the page Automation only. A macOS user looks for a command in the toolbar, and the other side has refresh, account and search.
- The page Automation has one line under its title for the next and the last pass. While stopped it says "No rule runs until you start", because "Auto Merge: On" is not the full truth while nothing runs.
- While started, a failed last pass is "Pass Failed", not "Running, failed", which contradicts itself. The Stop button says that it runs.
- The item is two items for the toolbar, one with and one without the word "Automation". The toolbar does not measure an item again when its text changes while the sidebar moves, and the next item is then over it.
- The tabs are the segmented control of the system. When they do not fit, a pop-up menu takes their place, because a cut name is not a name.
- Agents is now Sources and the first page of General is App, so no tab has the name of its row.
- Check: `Tests/RoundsAppTests/WindowPageTests.swift` (the 19 saved values), `Tests/RoundsAppTests/PageTabsTests.swift`, `Tests/AutoGitCoreTests/ActivityFeedTests.swift`. Not checked: VoiceOver by ear.

## D89: A pass reads GitHub in several calls

- Question (2027-01-01): most passes stopped with "Resource limits for this query exceeded". The one query of a pass (D19) had 95 open PRs of the user and 56 PRs of teammates, and failed 4 of 4 times. With 78 and 45 PRs, the size of the day before, it worked 3 of 3 times. Both parts grow. How does a pass read them?
- Choice: the searches in one call, then the user's open PRs in calls of 50, newest created first, until the last page. The fields, the rules and the schedule do not change. The slowest call now takes about 5 s, and GitHub stops a query at about 10 s.
- Order by creation time, because it never changes. A list by update time loses a PR that changes between two pages. The cursor of GitHub holds the time and the id of the last PR, not a count, so a PR that closes between two pages moves nothing (checked with the cursors of 4 closed PRs).
- A snapshot now has data from different times. It cannot start a wrong action:
  - A merge uses only the data of its own PR, which comes from one reply. A review or an approval uses only the data of its candidate, which comes from one reply. No rule compares two PRs or reads both lists. The searches skip a PR of the user ("your own PR").
  - The time from a read to its action exists with one query too. The guards are the same: `--match-head-commit` for a merge, `commit_id` for an approval, and the head commit in the notice for a review. The user's PRs come last, because a merge cannot be undone.
  - `@me` in a search and the login of each page must be the same account, or the fetch fails.
- Any failed call or GraphQL error fails the whole fetch. So do a cursor that does not move and a list with more than 20 pages.
- Cost: 13 points of the hourly limit of 5000 for a pass with 2 pages and 3 searches, the same as the one query. Each page more costs 2 points and about 4 s.
- Rejected: two calls with no pages, because 95 own PRs alone take 7 to 8 s and the list grows. Pages of 25, because a pass then takes 15 s in place of 12 s with no gain. A try again after the limit error, because the same query fails again. `mergeStateStatus` left out (it takes about half of the time), because Auto Merge needs it. Calls at the same time, because GitHub asks for calls one after the other.
- Limit: each search still reads its first 100 PRs (created in the last 72 hours, GH-8).
- Check: `Tests/AutoGitCoreTests/PassFetchTests.swift`.

## D90: The tabs are in the toolbar, and the pages have more air

- Question (2027-01-02): the owner looked at version 0.2.0.23 beta and asked for the tabs at the top in the native macOS glass, and for "airy" elements with more gaps.
- Choice (the owner asked for the place and the glass; the values come from pictures, 2027-01-02): the tabs are an item of the window toolbar, and the system draws the glass. This replaces the place under the title of D88 and the values of D87. The widest card, the left start and the text sizes stay.
- `NSSegmentedControl` with the role `tabs`, and not `.pickerStyle(.tabs)`, because the SwiftUI style makes each tab as wide as the widest one. Rejected: a glass bar under the toolbar, because all items fit in the toolbar at the default window.
- On the pages of Automation the line of the next and the last pass is the only line under the title. The line on what the page is for goes, because the first card says it.
- The scope of Activity is a menu, because a second segmented control beside the tabs looks like tabs. The line under the title says which runs show, because a dry run must not look like a live pass.
- The states of the other tabs are only in the menu in a narrow window. The open page has its state as a word at each width.
- A list has less air than a form: a row of two lines is 61 pt high (53 pt before), so about 12 of them fit in the default window (13 before, by calculation).
- AI Quota: 112 pt for the account and 96 pt for a limit, so four limits are in columns in the default window with the new edges.
- Limit: with the sidebar closed and a window of about 660 to 780 pt, the tabs of My PRs and Activity are a menu while the search field is open again (`DESIGN.md`).
- Check: `Tests/RoundsAppTests/PageLayoutTests.swift` (the place of the tabs and the title, the gaps, the help lines) and `Tests/RoundsAppTests/PageTabsTests.swift`. Not checked: VoiceOver by ear.
