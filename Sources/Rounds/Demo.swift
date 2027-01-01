import AppKit
import RoundsCore

/// The app's settings store: `UserDefaults.standard`, or in demo mode a store that reads nothing and saves nothing, so
/// a demo run shows the default settings and never changes the user's. UserDefaults is thread-safe.
nonisolated(unsafe) let appDefaults: UserDefaults = Demo.isOn ? EmptyDefaults(suiteName: "com.henryqw.rounds.demo")! : .standard

/// The typed getters and setters of `UserDefaults` all go through these two.
private final class EmptyDefaults: UserDefaults {
    override func object(forKey defaultName: String) -> Any? { nil }
    override func set(_ value: Any?, forKey defaultName: String) {}
}

/// Demo mode, for the README and website pictures (`scripts/screenshots.sh`) and the frame checks (`scripts/check-frames.sh`). `--demo` shows fixed placeholder
/// sessions and reads no source, hook file or setting; every source is on. `--demo-scene <name>` opens one window after
/// launch, with no key or pointer events (window-why: with the Why This State… popover; window-bouncer: with a Bouncer pool;
/// window-workers: with two workers under an Orca chat, folded; window-workers-open: the same, unfolded; window-last-call: on
/// Last Call); `--demo-appearance light|dark`
/// sets the appearance; `--demo-awake indefinite|timed|app` keeps the Mac awake in looks only (timed: 42 minutes left);
/// `--demo-quota` sets the state of the AI Quota page (`showQuota`);
/// `--demo-dark` shows the mark and the menu of dark screens, with no black window.
enum Demo {
    static let isOn = CommandLine.arguments.contains("--demo")
    private static let scene = argument("--demo-scene")
    /// `--demo-snapshot <file>`: 4 s after launch the app draws its own largest window into this PNG and quits. For a
    /// check from a terminal that has no Screen Recording permission (the app needs none to draw itself). The scene
    /// then takes no focus, so it never takes the user's keystrokes; the window has the look of an inactive window.
    static let snapshot = argument("--demo-snapshot")
    /// `--demo-pages <folder> --demo-sizes <width>x<height>,…`: the app draws every page of the sidebar in each size into
    /// `<folder>/<size>/<page>.png` and quits. Nothing comes on the screen. `PageLayoutTests` measures the pictures.
    static let pages = argument("--demo-pages")
    /// `--demo-key` lets the Rounds window take the focus from the user's app (see the Demo of House Rules).
    static let takesFocus = CommandLine.arguments.contains("--demo-key")
    /// The content size of the Rounds window: `--demo-size`, else the first size, larger for
    /// `settings-organizations`, which then shows both columns and both demo organizations.
    static var windowSize: NSSize {
        snapshotSize ?? (scene == "settings-organizations" ? NSSize(width: 1180, height: 900) : NSSize(width: 960, height: 908))
    }
    /// `--demo-size <width>x<height>`: the content size in points of the Rounds window, and of the window that the snapshot draws.
    private static let snapshotSize: NSSize? = argument("--demo-size").flatMap { text in
        size(text)
    }

    private static func size(_ text: String) -> NSSize? {
        let parts = text.split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? NSSize(width: parts[0], height: parts[1]) : nil
    }

    @MainActor private static func drawPages(into folder: URL, sizes: [String]) async {
        showQuota(nil)
        SettingsState.shared.show(.general)
        do {
            try await Task.sleep(for: .seconds(1))
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == SettingsState.windowID }) else { throw CocoaError(.fileNoSuchFile) }
            for name in sizes {
                guard let size = size(name) else { throw CocoaError(.formatting) }
                let folder = folder.appending(path: name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // The screen limits the size of a window that is on it, and the screen of a CI runner is low.
                window.orderOut(nil)
                window.setContentSize(size)
                try await Task.sleep(for: .milliseconds(500))
                for page in SettingsPage.allCases {
                    SettingsState.shared.page = page
                    try await Task.sleep(for: .milliseconds(300))
                    prepareSnapshot()
                    try await Task.sleep(for: .milliseconds(50))
                    try draw(window).write(to: folder.appending(path: page.rawValue + ".png"))
                }
            }
        } catch {
            FileHandle.standardError.write(Data("pages: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        exit(0)
    }
    /// Scenes with no session in Your Turn: the running pill, and windows that open on Last Call with the Another round?
    /// banner. window-turn starts so, and after 2 s two sessions need the user, for `scripts/watch-frames.sh` (the banner
    /// goes as the rows come); window-slide does so 0.1 s into the opening slide.
    private static var quiet: Bool { ["window-quiet", "pill-running", "window-turn", "window-slide"].contains(scene) }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    /// Called once the app has finished launching. Pill scenes need no window: the drawer shows the pill. `settings` opens
    /// the Rounds window at General; `settings-<page>` opens it at that page (`settings-agents`, `settings-tickets`,
    /// `settings-organizations`). House Rules is off there, unless the page is one of its own or `--demo-house-rules` is given.
    @MainActor static func start() {
        guard isOn else { return }
        switch argument("--demo-appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        switch argument("--demo-awake") {
        case "indefinite": KeepAwake.shared.start(minutes: nil)
        case "timed": KeepAwake.shared.start(minutes: 42)
        // No app has this bundle id, so it shows as the name.
        case "app": KeepAwake.shared.apps = ["Example Studio"]
        default: break
        }
        if CommandLine.arguments.contains("--demo-dark") { DarkScreens.shared.toggle() }
        DrawerSettings.shared.displays = [DisplayInfo(id: "demo-built-in", name: "Built-in Display", builtIn: true), DisplayInfo(id: "demo-desk", name: "Desk Display", builtIn: false)]
        DrawerSettings.shared.displaysOff = ["demo-desk"]
        if let pages {
            Task { await drawPages(into: URL(filePath: pages), sizes: (argument("--demo-sizes") ?? "960x908").split(separator: ",").map(String.init)) }
            return
        }
        if let snapshot {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { prepareSnapshot() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { writeSnapshot(snapshot) } }
        }
        // After the first layout pass, so the window opens at its fitted height.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                if let scene, scene.hasPrefix("settings") {
                    // settings-agents opens the Agents page, and so on.
                    SettingsState.shared.page = SettingsPage(rawValue: String(scene.dropFirst("settings-".count))) ?? .general
                    if SettingsState.shared.page == .quota {
                        showQuota(argument("--demo-quota"))
                        SettingsState.shared.show()
                    // The app menu's Settings… item (⌘,).
                    } else if let menu = NSApp.mainMenu?.items.first?.submenu, let item = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                        menu.performActionForItem(at: item)
                    }
                }
                if scene?.hasPrefix("window") == true {
                    if scene == "window-children" { PanelController.shared.state.expanded = ["demo-parser", "demo-notes"] }
                    if scene == "window-workers-open" { PanelController.shared.state.expanded = ["orca:demo-parcel"] }
                    if quiet || scene == "window-last-call" { PanelController.shared.state.filter = .yourTurn }
                    if snapshot == nil { NSApp.activate(ignoringOtherApps: true) }
                    PanelController.shared.show()
                    // window-why opens Why This State… on the row that needs input; window-why-report shows its report form,
                    // window-why-saved its confirmation (no file is written).
                    if scene?.hasPrefix("window-why") == true {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard let row = PanelController.shared.row("demo-search") else { return }
                            PanelController.shared.explain(row)
                            switch scene {
                            case "window-why-report": PanelController.shared.state.why?.step = .report
                            case "window-why-saved": PanelController.shared.state.why?.step = .saved(reportsDirectory().appending(path: "wrong-state-20261109-143200.json"))
                            default: break
                            }
                        }
                    }
                    if scene == "window-turn" || scene == "window-slide" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + (scene == "window-turn" ? 2 : 0.1)) { AppModel.shared.setDemoRows(rows(quiet: false)) }
                    }
                }
            }
        }
    }

    /// A sidebar list draws its rows with vibrancy, which only the window server blends: a view that draws itself gets
    /// empty rows. So the lists of the window take the plain appearance before the snapshot.
    @MainActor private static func prepareSnapshot() {
        func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
        for window in NSApp.windows where window.isVisible && window.level == .normal {
            if let snapshotSize { window.setContentSize(snapshotSize) }
            guard let root = window.contentView?.superview ?? window.contentView else { continue }
            for table in tables(root) where table.effectiveAppearance.allowsVibrancy {
                let dark = table.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                table.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                table.needsDisplay = true
            }
        }
    }

    /// Draws the largest window at the normal level (the pill is above it) with its title bar, and quits: exit 0 with the
    /// file written, exit 1 with no window or no file.
    @MainActor private static func writeSnapshot(_ path: String) {
        let window = NSApp.windows.filter { $0.isVisible && $0.level == .normal }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        do {
            guard let window else { throw CocoaError(.fileNoSuchFile) }
            try draw(window).write(to: URL(fileURLWithPath: path))
        } catch {
            FileHandle.standardError.write(Data("snapshot: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        exit(0)
    }

    /// Two pixels a point on each screen, so a hairline is as clear on a screen with one (a CI runner has one).
    private static func bitmap(_ size: NSSize) -> NSBitmapImageRep? {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 2)), pixelsHigh: Int(ceil(size.height * 2)), bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        image?.size = size
        return image
    }

    /// The window with its title bar, as a PNG.
    @MainActor private static func draw(_ window: NSWindow) throws -> Data {
        guard let view = window.contentView?.superview ?? window.contentView,
              let image = bitmap(view.bounds.size) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: image)
        // A list draws its rows in views of their own, which the draw of the window leaves out: draw each row over it,
        // inside the part of its list that shows (rows scroll under the bars at the head and the foot of a sidebar).
        if let context = NSGraphicsContext(bitmapImageRep: image) {
            func rows(_ v: NSView) -> [NSTableRowView] { (v as? NSTableRowView).map { [$0] } ?? v.subviews.flatMap(rows) }
            func place(_ part: NSView) -> NSRect {
                var frame = part.convert(part.bounds, to: view)
                if view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
                return frame
            }
            func draw(_ part: NSView) {
                guard let bitmap = bitmap(part.bounds.size) else { return }
                part.cacheDisplay(in: part.bounds, to: bitmap)
                bitmap.draw(in: place(part), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            for row in rows(view) where !row.isHidden {
                NSGraphicsContext.saveGraphicsState()
                if let scroll = row.enclosingScrollView {
                    let insets = scroll.contentInsets
                    var shown = scroll.bounds
                    shown.origin.y += scroll.isFlipped ? insets.top : insets.bottom
                    shown.size.height -= insets.top + insets.bottom
                    var clip = scroll.convert(shown, to: view)
                    if view.isFlipped { clip.origin.y = view.bounds.height - clip.maxY }
                    NSBezierPath(rect: clip).addClip()
                }
                if row.isSelected {
                    // The selection of a list in a window that is not active: a grey fill. The row's own fill needs the
                    // window server and draws black here.
                    window.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
                        NSBezierPath(roundedRect: place(row), xRadius: 6, yRadius: 6).fill()
                    }
                    row.subviews.filter { $0 is NSTableCellView }.forEach(draw)
                } else {
                    draw(row)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }

    /// The placeholder sessions: every state, a Ready row the user opened (seen), a starred row, a parent with a direct and an isolated child, background
    /// tasks, one and two PRs, and rows from Claude, Codex, herdr (pi) and two Orca bots, Scout on another Mac. Neutral titles and folders only. `quiet`: no
    /// session in Your Turn, so Ready ones are Finished; pill-ready keeps Ready but no session that needs input;
    /// pill-attention has no failure (the orange pill), pill-failed has one (the red pill), pill-idle has no sessions (the clear pill).
    static func rows(now: Date = Date(), quiet: Bool = quiet) -> (claude: [SessionRow], codex: [SessionRow], herdr: [SessionRow], orca: [SessionRow]) {
        if scene == "pill-idle" { return ([], [], [], []) }
        let ready: SessionState = quiet ? .finished : .ready
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let root = "/Users/demo/Projects/"
        func claude(_ id: String, _ title: String, _ folder: String, _ status: SessionStatus, prs: [(Int, String)] = [],
                    starred: Bool = false, parent: String? = nil, focused: Date? = nil, branch: String = "main") -> SessionRow {
            var json: [String: Any] = [
                "sessionId": id, "cliSessionId": id, "cwd": root + folder, "title": title, "isArchived": false, "isStarred": starred,
                "lastActivityAt": status.since.timeIntervalSince1970 * 1000, "branch": branch,
                "prs": prs.map { ["prNumber": $0.0, "state": $0.1, "url": "https://github.com/example/\(folder)/pull/\($0.0)"] },
            ]
            if let focused { json["lastFocusedAt"] = focused.timeIntervalSince1970 * 1000 }
            if let parent { json["spawnedFrom"] = ["sessionId": parent, "title": "", "userFork": false] }
            return SessionRow(session: try! DesktopSession(json: JSONSerialization.data(withJSONObject: json)), status: status)
        }
        let yourTurn = quiet || scene == "pill-ready" ? [] : [
            claude("demo-search", "Add search to the docs", "atlas", SessionStatus(.needsInput, "Permission: Bash", since: ago(3))),
        ] + (scene == "pill-attention" ? [] : [
            claude("demo-login", "Fix login redirect", "harbor", SessionStatus(.failed, "error", since: ago(7)), branch: loginBranch),
        ])
        let claudeRows = yourTurn + [
            claude("demo-parser", "Refactor the parser", "atlas", SessionStatus(.working, "Edit", since: ago(1)), prs: [(42, "OPEN")]),
            claude("demo-parser-tests", "Write parser tests", "atlas", SessionStatus(.working, "Bash", since: ago(2)), parent: "demo-parser"),
            claude("demo-tokenizer", "Try a faster tokenizer", "atlas-tokenizer", SessionStatus(ready, "review", since: ago(9)), parent: "demo-parser"),
            claude("demo-notes", "Update the release notes", "notes", SessionStatus(.background, "2 tasks", since: ago(4), tasks: [
                BackgroundTask(type: "shell", description: "Build the site"),
                BackgroundTask(type: "subagent", description: "Check for broken links"),
            ])),
            claude("demo-dark", "Add dark mode to settings", "harbor", SessionStatus(ready, "review", since: ago(25)), prs: [(118, "MERGED"), (121, "OPEN")],
                   focused: ago(20)),
            claude("demo-flags", "Clean up old flags", "harbor", SessionStatus(.stopped, since: ago(48)), prs: [(97, "CLOSED")]),
            claude("demo-cache", "Tune the cache settings", "harbor", SessionStatus(.offline, "remote", since: ago(95))),
            claude("demo-plan", "Plan the next release", "notes", SessionStatus(.finished, since: ago(130)), prs: [(110, "MERGED")], starred: true),
        ]
        // window-bouncer: a Bouncer with a working Bartender (three Barbacks) and a finished one.
        var bartender = claude("demo-bar-1", "🍸 [T-1] [Dev] Speed up search", "atlas-t1", SessionStatus(.working, "Agent", since: ago(1)), parent: "demo-bouncer")
        bartender.barbacks = 3
        let bouncerRows = scene != "window-bouncer" ? [] : [
            claude("demo-bouncer", "🚪 Bouncer atlas", "atlas", SessionStatus(.working, "Agent", since: ago(1))), bartender,
            claude("demo-bar-2", "🍸 [T-2] [Review] Fix the index", "atlas-t2", SessionStatus(.finished, since: ago(6)), parent: "demo-bouncer"),
        ]
        let codexRows = [
            SessionRow(thread: CodexThread(id: "demo-tests", title: "Speed up the test suite", cwd: root + "harbor", branch: "main",
                                           updatedAt: ago(1), rolloutPath: ""), status: SessionStatus(.working, "Thinking", since: ago(1))),
            SessionRow(thread: CodexThread(id: "demo-guide", title: "Write the upgrade guide", cwd: root + "notes", branch: "main",
                                           updatedAt: ago(60), rolloutPath: ""), status: SessionStatus(.finished, since: ago(60))),
        ]
        // herdr reports agents only through its socket; the same JSON gives the same rows.
        let agents: [[String: Any]] = [
            ["pane_id": "p1", "agent": "pi", "agent_status": "working", "terminal_title_stripped": "π - Fix flaky upload test - atlas",
             "cwd": root + "atlas", "agent_session": ["kind": "path", "value": "/Users/demo/.pi/upload.jsonl"]],
            ["pane_id": "p2", "agent": "pi", "agent_status": quiet ? "idle" : "done", "terminal_title_stripped": "π - Review the API changes - notes",
             "cwd": root + "notes", "agent_session": ["kind": "path", "value": "/Users/demo/.pi/api.jsonl"]],
        ]
        let response = try! JSONSerialization.data(withJSONObject: ["result": ["agents": agents]])
        let herdrRows = try! parseHerdrAgents(response).enumerated().map { i, agent in
            SessionRow(agent: agent, status: herdrStatus(agent.agentStatus, since: ago(i == 0 ? 2 : 15)))
        }
        func chat(_ id: String, _ title: String, _ bot: String, _ state: String, _ minutes: Double, outcome: String? = nil,
                  monitoring: Bool = false, ask: String? = nil, workspace: String? = nil, parent: String? = nil) -> SessionRow {
            let signals = OrcaSignals(state: state, outcome: outcome, isMonitoring: monitoring, isUnread: state == "done" && !quiet,
                                      items: ask == nil ? 0 : 1, since: ago(minutes))
            return SessionRow(orca: OrcaChat(id: id, title: title, bot: bot, cwd: workspace.map { root + $0 } ?? "/Users/demo/Bots/" + bot,
                                             signals: signals, ask: ask, parentId: parent, worktreeId: workspace,
                                             server: bot == "Scout" ? OrcaServer(name: "mini", on: "mini") : nil))
        }
        let waits = quiet || scene == "pill-ready" ? [] : [
            chat("demo-backup", "Check the nightly backup", "Scout", "waiting", 6),
            chat("demo-photos", "Plan the photo import", "Scout", "done", 14, outcome: "success", ask: "Which date format should the import use?"),
            chat("demo-calendar", "Tidy the shared calendar", "Maple", "blocked", 11),
        ]
        let workers = scene?.hasPrefix("window-workers") != true ? [] : [
            chat("demo-packing", "Draft the packing list", "Maple", "working", 1, workspace: "packing", parent: "demo-parcel"),
            chat("demo-trains", "Compare the train times", "Maple", "waiting", 5, workspace: "trains", parent: "demo-parcel"),
        ]
        let orcaRows = waits + workers + [
            chat("demo-apps", "Compare three note apps", "Scout", "done", 32, outcome: "success"),
            chat("demo-reading", "Sort the reading list", "Maple", "done", 41, outcome: "success"),
            chat("demo-parcel", "Watch the parcel status", "Maple", "working", 2, monitoring: true),
        ]
        return (bouncerRows + claudeRows, codexRows, herdrRows, orcaRows)
    }

    private static let loginBranch = "fix/doc-123-login-redirect"

    /// Classifier inputs that give the demo rows their states, for Why This State…: herdr and Codex rows, and the Claude
    /// rows whose state one hook line gives (Needs input, Working, Failed, Background).
    static func input(for row: SessionRow, now: Date) -> StateInput? {
        let since = row.status.since
        switch row.source {
        case .herdr(let agent): return .herdr(status: agent.agentStatus, since: since)
        case .codex(let thread):
            let turn = CodexTurn(kind: row.status.state == .working ? .started : .completed, at: since)
            return .codex(thread, hook: nil, turn: turn, live: true)
        case .claude(let session):
            let line: HookLine? = switch row.status.state {
            case .needsInput: HookLine(at: since, event: "PermissionRequest", detail: "Bash", backgroundTasks: nil, cronSchedules: [])
            case .working: HookLine(at: since, event: "PreToolUse", detail: row.status.detail, backgroundTasks: nil, cronSchedules: [])
            case .failed: HookLine(at: since, event: "StopFailure", detail: "", backgroundTasks: nil, cronSchedules: [])
            case .background: HookLine(at: since, event: "Stop", detail: "", backgroundTasks: row.status.tasks.count, cronSchedules: [], tasks: row.status.tasks)
            default: nil
            }
            guard let line else { return nil }
            return .claude(ClassifierInput(session: session, hook: HookState(last: line), tail: nil, claudeRunning: true, now: now))
        case .orca(let chat): return .orca(chat.signals)
        case .pi: return nil
        }
    }

    /// The waits the History page shows in demo mode: the same each run, 2 to 7 a day in work hours over 30 days, from
    /// the demo's titles, folders and agents. Each ends before `now`.
    nonisolated static func history(now: Date = Date()) -> [WaitInterval] {
        let waits: [(title: String, project: String, source: String, rowId: String)] = [
            ("Add search to the docs", "atlas", "claude", "demo-search"), ("Fix login redirect", "harbor", "claude", "demo-login"),
            ("Refactor the parser", "atlas", "claude", "demo-parser"), ("Speed up the test suite", "harbor", "codex", "codex:demo-tests"),
            ("Update the release notes", "notes", "claude", "demo-notes"), ("Review the API changes", "notes", "pi", "demo-api"),
            ("Write the upgrade guide", "notes", "codex", "codex:demo-guide"), ("Add dark mode to settings", "harbor", "claude", "demo-dark"),
        ]
        var seed: UInt64 = 42
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        var intervals: [WaitInterval] = []
        for day in 0..<30 {
            let date = calendar.date(byAdding: .day, value: -day, to: today)!
            // Fewer waits on the weekend.
            let count = calendar.isDateInWeekend(date) ? next(2) : 2 + next(6)
            for _ in 0..<count {
                let w = waits[next(waits.count)]
                let state = [SessionState.needsInput, .needsInput, .needsInput, .failed, .ready, .ready][next(6)]
                let start = date.addingTimeInterval(TimeInterval((8 + next(10)) * 3600 + next(60) * 60))
                let end = start.addingTimeInterval(TimeInterval(60 + next(state == .ready ? 15 : 9) * 120 + next(60)))
                guard end < now else { continue }
                intervals.append(WaitInterval(start: start, end: end, state: state, source: w.source, rowId: w.rowId, project: w.project, title: w.title))
            }
        }
        return intervals
    }

    /// The AI Quota page: `list` (nil), `hidden` (3 accounts) and `all-hidden`, `no-answer` and `refused` (with the last values),
    /// `refresh-account`, `refresh-service` and `refresh-all` (while they work), `refreshed` and `just-updated` (after them), `no-refresh-key`,
    /// `setup`, `sheet` or `none`.
    @MainActor private static func showQuota(_ name: String?, now: Date = Date()) {
        if name == "setup" { return }
        if name == "sheet" { return SettingsState.shared.quota.openSheet(nil) }
        let problem: QuotaStore.Problem? = switch name {
        case "no-answer": .noAnswer
        case "refused": .keyRefused
        default: nil
        }
        let readAt = problem == nil ? now : now.addingTimeInterval(-42 * 60)
        let accounts = switch name {
        case "none": [DemoAccount]()
        case "all-hidden": quotaAccounts.filter(\.hasPin)
        default: quotaAccounts
        }
        let store = QuotaStore.shared, reply = quota(accounts, now: readAt)
        let refreshing: RefreshTarget? = switch name {
        case "refresh-account": reply.accounts.first.map(RefreshTarget.account)
        case "refresh-service": .service("claude")
        case "refresh-all": .all
        default: nil
        }
        let outcome: QuotaOutcome? = ["refreshed", "just-updated"].contains(name) ? QuotaOutcome(target: .all, time: now, results: reply.accounts.map { account in
            let result: QuotaResult = name == "just-updated" ? .justUpdated : account.name == "Account L" ? .notUpdated : account.isOn ? .updated : .notAsked
            return QuotaRefreshed(account: account, result: result)
        }) : nil
        store.setDemo(address: try! MagpieAddress("https://magpie.example"), reply: reply, readAt: readAt, problem: problem,
                      refreshKey: name == "no-refresh-key" ? .none : .set, refreshing: refreshing, outcome: outcome)
        for account in reply.accounts where name == "all-hidden" || name == "hidden" && ["Account G", "Account I", "Account N"].contains(account.name) {
            store.setHidden(account, true)
        }
    }

    private struct DemoAccount {
        let service: String, name: String, plan: String?
        /// Minutes since magpie read it.
        var age: Double? = nil
        /// `left`: the fields of magpie (nil: not read since the reset). `hours`: to the reset.
        var limits: [(name: String, left: [String: Any]?, hours: Double?)] = []
        var error: String? = nil
        var isOn = true
        /// Without a pin, the user cannot hide the account.
        var hasPin = true
    }

    private static func percent(_ left: Double) -> [String: Any] { ["remaining": left] }

    /// The limits of a Claude plan. magpie marks the credits, an extra, with `aside`.
    private static func claude(_ five: Double?, _ fiveHours: Double, _ week: Double?, _ weekHours: Double, _ model: Double?, credits: Double = 0)
        -> [(name: String, left: [String: Any]?, hours: Double?)] {
        [("5 hours", five.map(percent), fiveHours), ("7 days", week.map(percent), weekHours), ("7 days · Fable", model.map(percent), weekHours),
         ("Usage credits", ["remaining": credits, "aside": true], nil)]
    }

    private static var quotaAccounts: [DemoAccount] {
        [
            DemoAccount(service: "claude", name: "Account A", plan: "Max", age: 4, limits: claude(100, 4, 87, 140, 100)),
            DemoAccount(service: "claude", name: "Account B", plan: "Max", age: 26, limits: claude(72, 3, 83, 140, 0, credits: 40)),
            DemoAccount(service: "claude", name: "Account C", plan: "Max", age: 2, limits: claude(14.9, 1, 41, 118, 55)),
            DemoAccount(service: "claude", name: "Account D", plan: "Max", age: 86, limits: claude(100, 3, 9, 118, 100)),
            DemoAccount(service: "claude", name: "Account E", plan: "Max", age: 11, limits: claude(0, 1.5, 52, 23.5, 70)),
            DemoAccount(service: "claude", name: "Account F", plan: "Max", age: 146, limits: claude(100, 2, 0, 70, 0)),
            DemoAccount(service: "claude", name: "Account G", plan: "Max", age: 16 * 1440, limits: claude(nil, 0, nil, 0, nil)),
            DemoAccount(service: "claude", name: "Account H", plan: "Max", age: 312, limits: claude(nil, 0, 64, 70, 100)),
            DemoAccount(service: "claude", name: "Account I", plan: "Pro", age: 2 * 1440, limits: claude(nil, 0, 35, 46, 35), error: "signed out"),
            DemoAccount(service: "claude", name: "Account J", plan: "Pro", age: 5 * 1440, limits: claude(nil, 0, 77, 46, 100), isOn: false),
            DemoAccount(service: "codex", name: "Account K", plan: "Pro", age: 8, limits: [("7 days", percent(99), 164)]),
            DemoAccount(service: "codex", name: "Account L", plan: "Plus", age: 190, limits: [("5 hours", nil, 0), ("7 days", percent(58), 118)], error: "no answer"),
            DemoAccount(service: "copilot", name: "Account M", plan: "Pro", age: 8, limits: [("Premium requests", percent(92), 46), ("Chat requests", percent(61), 46)], hasPin: false),
            DemoAccount(service: "grok", name: "Account N", plan: "SuperGrok"),
            // A service and a limit that Rounds does not know, and a long name.
            DemoAccount(service: "example", name: "Account O of the shared design team", plan: nil, age: 8,
                        limits: [("Images this month", ["text": true, "display": "12 of 50 images"], 46), ("Balance", ["balance": 12.4, "balanceText": "$12.40"], nil)]),
            DemoAccount(service: "example", name: "Account P", plan: nil, age: 8, limits: [("Balance", ["balance": -2.76, "balanceText": "$-2.76"], nil)]),
        ]
    }

    /// The two answers of magpie for the accounts, read at `now`.
    private static func quota(_ accounts: [DemoAccount], now: Date) -> QuotaReply {
        func time(_ hours: Double) -> String { now.addingTimeInterval(hours * 3600).formatted(.iso8601) }
        func body(_ items: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: ["data": items]) }
        let quotas = accounts.filter { !$0.limits.isEmpty }.map { account in
            var item: [String: Any] = ["provider": account.service, "user": account.name, "name": "Example AI", "alias": account.name]
            item["pin"] = account.hasPin ? account.name : nil
            item["readAt"] = account.age.map { time(-$0 / 60) }
            item["error"] = account.error
            item["windows"] = account.limits.map { limit in
                var window = limit.left ?? ["remaining": 100, "notReadSince": time(-1)]
                window["name"] = limit.name
                if limit.left != nil { window["resetsAt"] = limit.hours.map(time) }
                return window
            }
            return item
        }
        let listed = accounts.map { account in
            var item: [String: Any] = ["provider": account.service, "user": account.name, "pin": account.name, "kind": "account", "label": account.name, "on": account.isOn]
            item["plan"] = account.plan
            return item
        }
        return try! QuotaReply(quotas: body(quotas), accounts: body(listed))
    }

    /// The tickets `TicketStore` shows in demo mode, by lookup: a Linear issue on the login row's branch, the GitHub
    /// issue that PR #42 closes, and each demo PR.
    static func tickets(now: Date = Date()) -> [(Lookup, TicketService, [Ticket])] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let login = Ticket(url: URL(string: "https://linear.app/example/issue/DOC-123")!, identifier: "DOC-123", service: .linear,
                           title: "Fix the login redirect after an expired session", stateName: "In Progress", stateType: "started",
                           person: "Demo User", updatedAt: ago(40))
        let issue = Ticket(url: URL(string: "https://github.com/example/atlas/issues/812")!, identifier: "#812", service: .github,
                           repository: "example/atlas", title: "The parser fails on nested lists", stateName: "Open", stateType: "open",
                           person: "demo", updatedAt: ago(90))
        let prs: [(String, Int, String, String)] = [
            ("atlas", 42, "OPEN", "Refactor the parser"), ("harbor", 118, "MERGED", "Add dark mode to settings"),
            ("harbor", 121, "OPEN", "Follow the system appearance"), ("harbor", 97, "CLOSED", "Remove old feature flags"),
            ("notes", 110, "MERGED", "Plan the next release"),
        ]
        return [(.branch(loginBranch), .linear, [login])] + prs.map { folder, number, state, title in
            let url = URL(string: "https://github.com/example/\(folder)/pull/\(number)")!
            let pr = Ticket(url: url, identifier: "#\(number)", service: .pullRequest, repository: "example/\(folder)", title: title,
                            stateName: state.capitalized, stateType: state.lowercased(), person: "demo", updatedAt: ago(30))
            return (.pr(url), .github, [pr] + (number == 42 ? [issue] : []))
        }
    }
}
