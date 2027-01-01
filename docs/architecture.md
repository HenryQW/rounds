# Architecture and ownership

Use this map to find the owner of a change. [The specification](spec.md) defines app behavior. [DESIGN.md](../DESIGN.md) defines the native design, and [GLOSSARY.md](../GLOSSARY.md) defines the product terms. The [Bouncer decision log](bouncer-mode/decisions.md) records the owner's workflow decisions.

## Dependency map

```mermaid
flowchart LR
    Sources["Claude desktop, Codex, Pi, Herdr and Orca"] --> App["Rounds app"]
    Agents["Claude Code and Codex hooks"] --> Hook["rounds-hook"]
    Hook --> State[("Local hook files")]
    State --> App
    Hook --> Core["RoundsCore"]
    App --> Core
    App --> Sparkle["Sparkle"]
    App --> SignedService["Keychain service in release-signed builds"]
    SignedService --> Keychain["Login Keychain"]
    App --> External["Linear, GitHub, Telegram, Bark and magpie"]
    App --> Orca["Orca's command"]
    Desktop["Claude desktop plugin engine"] --> Bouncer["Bouncer plugin"]
    Bouncer --> Data[("Bouncer records and session titles")]
    Data -->|Titles in Claude desktop sessions| Sources
    Site["Blume website"] --> Releases["Release assets and Homebrew"]
```

| Boundary | Entry point and contract | Checks |
| --- | --- | --- |
| Native app | [`Package.swift`](../Package.swift) declares `Rounds`, `RoundsCore` and `rounds-hook`. `RoundsCore` owns model types and rules, with platform libraries and no package dependencies. | `scripts/test.sh --no-parallel`; `scripts/check-architecture.sh` checks the manifest and the core's active macOS imports in Debug and Release. |
| Shared looks | `Package.swift` declares `RoundsUI`: the style scale, the age text of a row (`RowAge`), the colours, state mark, section heading and error line of a list page (`FilledMark`, `FoldHeading`, `ErrorLine`), the layout of every page (`PageLayout`), the page of cards (`SettingsPageForm`), the top of a page with no cards (`PageTop`) and the setting row, the step of a rule with its tiles and arrows (`RuleStepView`, `RuleTile`, `RuleArrow`), and the author line. `Rounds` and `AutoGit` use it; it imports neither. | [`scripts/check-style.sh`](../scripts/check-style.sh) |
| Automation (off by default) | `Package.swift` declares `AutoGitCore` (models, rules and the record, with no UI imports) and `AutoGit` (its rows and status row of the session window, and its list pages, settings pages and the head of the page Automation in the Rounds window). `Rounds` owns the one window, its sidebar and the page that shows. It calls only `AutoGitFeature` and the views of Automation; it uses the `gh` words and search of `GitHubState`. [Requirements](auto-git/requirements.md) own its behaviour. | `AutoGitCoreTests`, [`scripts/check-style.sh`](../scripts/check-style.sh) |
| Steps of the rules | `MergeCheck` in `AutoGitCore` owns which check gives which block, and `Events.tells` which block gives a notice. `Sources/AutoGit/AutoMergeRule.swift` and `Sources/AutoGit/WorkflowRule.swift` make the steps of Auto Merge and Workflow from the settings and those two. The outcomes of the steps of Auto Review in `Sources/AutoGit/AutoReviewRule.swift` are written by hand. The tests compare them with `MergeRules`, `Events`, `Pass.plan` and the search of `GitHubData`. `RoundsUI` draws them. | `AutoMergePageTests`, `AutoReviewPageTests` and `WorkflowPageTests` in `Tests/RoundsAppTests` |
| App bundle | [`scripts/bundle.sh`](../scripts/bundle.sh) assembles the Swift executables, Pi extension and Sparkle. Release-signed builds also include the Keychain service. Beta and Stable publish distinct appcasts. | [Release verification](../website/docs/release.md) checks bundle identity, update metadata and signatures. |
| Bouncer plugin (Claude desktop, Claude Code CLI, Pi) | [Plugin manifest](../plugins/bouncer/.claude-plugin/plugin.json), `hooks/register.tsx` and `skills/bouncer/` use the Claude plugin engine and local commands. In the CLI, `bouncer-sessions` keeps each Bartender as an interactive Claude Code session in a Herdr pane (`herdr agent start`, `herdr agent prompt`), the plugin's Stop hook in that session writes its turn-end note, and the `monitors/monitors.json` monitor reports the note. | [Bouncer test instructions](../plugins/bouncer/README.md#develop-and-test) cover script fixtures and engine tests. |
| Pi Bouncer (dropped 2026-12-07) | [Claim loop](bouncer-mode/pi-loop.md) ran through Pi extensions and scripts in the `henry` skill. It stays for reference only. | [Live test report](bouncer-mode/pi-loop-test.md) records its first run. |
| Website | [`website/package.json`](../website/package.json) pins the Blume build. `website/blume.config.ts` and `website/theme.css` own web presentation. The install page and script reference the published release. | `pnpm validate` and `pnpm build` from `website/`. |

## State and rule owners

| Concept | Authority | Consumers and constraints |
| --- | --- | --- |
| Agent observations | `DesktopSession`, `HookLine`, `Codex`, `Pi`, `Herdr`, `OrcaChats` and `TranscriptTail` in `Sources/RoundsCore` parse the [source contracts](spec.md#2-data-sources). `AppModel` schedules refreshes and owns the Claude and Codex file caches. `PiSource` owns Pi caches, process data and inferred Herdr pane links. `OrcaMonitor` owns the Orca polls, apart for each Mac with bots, and `OrcaPoll` their backoff. | Desktop session data, Codex's SQLite database and agent logs belong to their source apps. The Rounds hook and Pi extension write local state for Rounds. |
| Displayed session and explanation | `SessionRow` owns row identity. `AppModel` owns a `SessionSnapshot` per source. The source classifier decides the state. `StateInput` replays that decision. | `Grouping` applies marks and parent-child rules. Diagnostic inputs leave with their rows. `WrongStateReport` writes a redacted replay fixture. |
| Project and organization | `Projects.swift` owns display grouping. `OrganizationBoundary` verifies a folder and its worktree link for outbound permission. | Project grouping can use a best-effort path. Organization permission uses the real path and requires a Git backlink for worktrees. A worktree stays local when its repository has no rule or cannot be proved, also when its own folder has a rule. |
| Marks, filters and preferences | `AppModel` owns session marks and filter state. The preferences used by app modules live in the app's `UserDefaults` store. | The current UI paths read and write these values. `DESIGN.md` defines color and interaction semantics. |
| Keep Awake | `AwakeSession` in `Sources/RoundsCore/KeepAwake.swift` decides if and why the Mac stays awake. `MouseMove` owns the time of the mouse move. `KeepAwake` owns the timer, the settings and one `AwakeHold`. `UserInput` makes the move and owns the time since the last real input. | The pill and the Keep Awake page read `KeepAwake`; the page also reads `DarkScreens`, which can hold the Mac awake alone. `PushStore` reads `UserInput`, and no other code reads the idle time of the system. Another feature that keeps the Mac awake makes its own `AwakeHold` ([5.9](spec.md#59-keep-awake)). |
| Dark Screens | `DarkState` in `Sources/RoundsCore/DarkScreens.swift` decides if the screens are dark. `DarkScreens` owns the switch, the saved state, the timer, one `AwakeHold` and the lock when a display stays bare. `BlackWindows` owns the windows. | The pill and the Dark Screens page read `DarkScreens`. It turns its `HotkeyManager` on and off, and no other code does ([5.10](spec.md#510-dark-screens)). |
| Ticket discovery and cache | `TicketData` and `Tickets` own local lookup rules and ticket values. `TicketStore` owns cache lifetime, batching and service backoff. | The cache is `tickets.json` in Rounds' application support folder. A service error can retain an older entry. |
| Alerts and history | `PushQueue` owns remote event identity. `PushStore` checks eligibility, sends and plays local sounds. `WaitTracker` owns wait intervals and `HistoryStore` appends them. | A remote alert sends once per channel, with no retry. `PushMessage` refuses an Orca chat, so its text stays on the Mac. History records completed waits in local daily files. |
| AI quota | `Quota.swift` in `Sources/RoundsCore` owns the requests to magpie, the parse, the state of each account, and the accounts and columns of a service. `QuotaStore` owns the address, both keys, the reads, the refresh and its result, the last good reply and the hidden accounts. `QuotaView` owns the page: the words of a limit (`QuotaWords`), columns or a grid and the width of the page (`QuotaLayout`), and the folds and the selection (`QuotaPageState`). | `MagpieConnection` makes each request. Two of them make magpie ask the AI providers: the refresh, and the read without `kept=1`. A GET at the path of the refresh asks nobody, and tells the kind of a key. Only `QuotaStore.refresh` sends them, and only for an action of the user. macOS 27.0.1 can refuse http to `100.64.0.0/10` (error -1022) while the same process also uses loopback http or an http proxy; Rounds does neither by default, only with a Bark server on http or a proxy that the user sets. No session data goes to magpie ([2.12](spec.md#212-ai-quota-magpie)). |
| Credentials and outbound permission | `OrganizationPolicyStore` owns the local rules, permissions and lease. `OutboundSession` refuses redirects and cookies. The Keychain owns the Linear, push and magpie credentials. The GitHub CLI owns GitHub login. | `TicketStore` and `PushStore` check the current destination and session before a send. Their status checks use no session data. |
| Errors and logs | Loaders own input errors. `AppModel` surfaces persistent source failures. Each remote store reports its service's status and timing. | [Data source rules](spec.md#2-data-sources) define the retry and privacy behavior per operation. Logs omit credentials. |
| Bouncer configuration | `userConfig` in the plugin manifest owns defaults. The hook reads engine options. `bouncer_config.py` owns the scripts' stored option lookup. | Title and ledger commands retain their documented environment overrides. `bouncer-data` owns the script-side data path and migration. |
| Bouncer workflow and data | [The skill](../plugins/bouncer/skills/bouncer/SKILL.md) routes requests. Its commands own the queue, questions, grants, decisions and ledger operations. | Session titles identify the pool. Existing records and title formats remain readable across plugin updates. |
| Build and release | `Package.swift`, `Package.resolved`, `VERSION`, `CHANGELOG.md` and `website/package.json` own their respective dependency, version and release inputs. | Pull requests run native tests and Bouncer script fixtures. Signing and publishing run in Beta and release workflows. |

## Decisions in this round

| Decision | Reason | Verification |
| --- | --- | --- |
| Store rows and classifier inputs together by source. | A failed or empty refresh had cleared rows but could keep old inputs. Source lookup and `SessionRow.id` now identify the input. | `SessionSnapshotTests` checks refresh, removal, optional input and row-based equality. |
| Give Pi file and process state one owner. | A missing Pi home cleared Pi rows but could leave a fallback Herdr pane link. `PiSource` clears the whole source, and `AppModel` updates Herdr rows when links change. | `PiSourceTests` checks incremental refresh, movement between sessions, and removal of cached state and pane links. |
| Share only stored Bouncer option resolution. | The three script readers duplicated settings and manifest lookup. Option-specific overrides and blank-value rules have different callers. | Bouncer fixtures exercise the title, assignment and ledger paths together. |
| Share literal ticket lookup for the queue, grants and questions. | The queue and grants treated ticket keys as regular expressions and could read or replace entries for another key. The three commands use `bouncer-ticket-rows.sh` and keep their own ordering and closure rules. | Bouncer fixtures check distinct keys, position of replacements and decision-based question closure. |
| Route idle Bartenders by the complete repository name and check the active cap first. | The route had used the final word of current idle titles. It could also assign work at the cap or omit a legacy multiword status from the count. | Route fixtures check full names, suffix collisions, legacy titles, and assignment at the cap. |
| Check Keychain calls, Swift target declarations and imports before pull request tests. | Target declarations alone permit platform framework imports. A Swift Package Manager flag also accepted a transitive import in a negative probe. | `scripts/check-architecture.sh` scans the source list that Swift Package Manager resolves. Fixtures cover conditional imports, excluded files and target dependencies. |
| Use the same native test entry point locally and in workflows. | Command Line Tools need a macro plugin path. Xcode uses its toolchain directly. Both need serial tests for the existing timing cases. | The pull request workflow uses the same entry point as Beta and Stable. |

## Open work

| Area | Evidence and next scoped task | Condition |
| --- | --- | --- |
| Bouncer title grammar | The title writer, `bouncer-route`, `hooks/pool.ts` and `DesktopSession` consume overlapping parts. Current idle titles carry the complete repository name. A name such as `[Dev] repo` is ambiguous with a task whose key is `Idle`; the route counts it as busy. Bouncer activation still requires a single-word name. | Confirm which legacy titles active installations still produce before changing the format. Compare shared fixtures with a shared runtime and verify desktop engine support. |
| Bouncer path and ownership | The hook derives the repository from the session working directory. `bouncer-data` uses the main checkout and can move older records. The hook also owns the per-repository claim file. | Probe the desktop engine with alternate paths and simultaneous sessions before changing ownership or migration. |
| Bouncer persisted edits | Ticket matching is shared. The commands still write separate files, and decision edits update several files in sequence. | Test concurrent writers and recovery before changing the write mechanism. Preserve queue and question ordering. |
| Source refresh coordination | `AppModel` schedules refreshes and composes rows. `TicketStore` coalesces callbacks for the next main-queue turn, and receives Pi sessions to find refs for Herdr rows. | Keep the ticket callback order while isolating further source caches. Map consumers of Pi session paths before changing row identity. |
| Pi file paths | On macOS, a directory listing under `/var` can return `/private/var` where `resolvingSymlinksInPath()` returns `/var`. Pi file listings and extension lines can then disagree. | Before normalizing further, check saved row IDs, marks, and Herdr matches together. |
| Settings and design | The settings UI uses shared row helpers. Some controls and stores own their own preference reads and writes. | Inventory a setting's full read and write path when it changes. Keep its default and persistence key with its owner. Choose mockups before a design change. |
| Worktree resolution | Display grouping and outbound authorization both inspect `.git` pointers, with different verification rules. | Keep both policies. Share only byte parsing if fixtures preserve the authorization boundary and display fallback. |
| Additional automated checks | The macOS pull request job covers the native package and script fixtures. Plugin engine tests and website builds have separate local commands. | Add checks when their runtime inputs are available on a suitable runner and failures can identify the responsible module. |
