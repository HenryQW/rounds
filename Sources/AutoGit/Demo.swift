import AppKit
import AutoGitCore

/// Demo mode, for screenshots and UI checks with no user and no real data. `--demo` shows fixed placeholder data (owner
/// acme; alice is the user, bob and carol are teammates), runs no `gh`, writes nothing to GitHub, and reads or saves no
/// real data or settings: the record is a new placeholder file in the temp folder, and the settings are not read.
/// `--demo-scene <my-prs|activity|merged>` opens the Pull Requests window on that page after launch; it stays open.
/// `--demo-scene dry-run` opens Activity and runs a dry run, which is its first section.
/// The settings pages are scenes of Rounds Settings: `settings-house-rules`, `settings-auto-approve`, `settings-auto-merge`,
/// `settings-workflow`. `--demo-workflow normal|error|orca-off|empty` sets the state of the Workflow page (normal when
/// missing): two owners with a sent notice, a notice with no more tries, Orca not running with two notices that wait, or
/// no owner. `--demo-review approve|bot|no-bot` turns Auto Review on: it approves, asks a bot, or needs a bot. `window-prs` has the state `error`, so Last Call shows the notice with no more tries.
/// `--demo-key` lets the demo window take focus, so a check sees the active window's look (the toolbar and title draw
/// differently while it is key). It takes the focus from the user's app: use it only while the user is idle.
/// `--demo-active-rows` draws a selected row as in an active window, with no focus change.
/// `--demo-appearance light|dark` sets the appearance (`-AppleInterfaceStyle Light` does not override a dark system).
enum Demo {
    static let isOn = CommandLine.arguments.contains("--demo")
    static let takesFocus = CommandLine.arguments.contains("--demo-key")
    static let activeRows = isOn && CommandLine.arguments.contains("--demo-active-rows")
    static let store = FileManager.default.temporaryDirectory.appending(path: "auto-git-demo.sqlite")
    static let user = GitHubUser(login: "alice", avatarURL: nil)

    private static var scene: String? { argument("--demo-scene") }
    /// Rounds has its own demo scenes. House Rules shows in a demo only for one of its pages (a list page, or a page of
    /// Rounds Settings: `settings-house-rules`, `settings-auto-approve`, `settings-auto-merge`), or for the scene of the
    /// session window with its pull requests (`window-prs`). `--demo-house-rules` turns it on in every other scene: the
    /// Tickets and Notifications pages of Rounds Settings have rows that show only while it is on (WIN-4).
    static var showsAutoGit: Bool {
        let settings = scene.map { $0.hasPrefix("settings-") && AutoGitSettingsPage(rawValue: String($0.dropFirst("settings-".count))) != nil }
        return isOn && (page != nil || settings == true || scene == "window-prs"
                        || CommandLine.arguments.contains("--demo-house-rules"))
    }

    /// The scene of a dry run: Activity, with the dry run as its first section.
    private static let dryRunScene = "dry-run"
    /// The page of the Pull Requests window that the scene opens.
    private static var page: Page? { scene == dryRunScene ? .activity : scene.flatMap(Page.init(rawValue:)) }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    enum Workflow: String { case normal, error, orcaOff = "orca-off", empty }
    static var workflow: Workflow { argument("--demo-workflow").flatMap(Workflow.init) ?? (scene == "window-prs" ? .error : .normal) }
    private enum Review: String { case approve, bot, noBot = "no-bot" }
    private static var review: Review? { argument("--demo-review").flatMap(Review.init) }
    static var orca: Orca.State { workflow == .orcaOff ? .notRunning : .running }
    /// The Workflow page opens the Edit Owner sheet of its first route, or Add Owner when it has none.
    static let editsRoute = isOn && CommandLine.arguments.contains("--demo-edit")
    /// The first purpose is as long as a real one, so the sheet shows how a long purpose wraps.
    static let bots = [Orca.Bot(name: "Builder", specialty: "Runs the ticket work of acme: it picks up each ticket, opens the PR, "
                                    + "follows CI and the reviews, and asks the owner only when a decision is needed."),
                       Orca.Bot(name: "Reviewer", specialty: "Reviews the PRs of the side projects.")]

    /// Approve is off without `--demo-review`, so a dry run shows its note and grey marks; merge is on.
    static var config: ConfigFields {
        var c = ConfigFields()
        c.approve.enabled = review != nil
        c.approve.reviewer = switch review {
        case .bot: "bot:Reviewer"
        case .noBot: ApproveSettings.noBot
        case .approve, nil: ""
        }
        c.approve.authors = ["bob", "carol"]
        c.approve.owners = ["acme"]
        c.approve.approveWithoutChecks = true
        c.merge.enabled = true
        c.merge.deleteBranch = true
        c.linearWorkspace = "acme"
        if workflow != .empty {
            c.events = EventSettings(command: Orca.command, routes: [
                EventRoute(repo: "acme/*", recipient: workflow == .error ? "bot:Bulder" : "bot:Builder"),
                EventRoute(repo: "acme-labs/*", recipient: "bot:Reviewer", enabled: false, events: [.merged]),
            ])
        }
        return c
    }

    /// The user's open PRs (one of each state) and the teammates' PRs that the approve function looks at.
    static func snapshot(now: Date) -> GitHubData.Snapshot {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let prs = [
            mine("acme/api", 1234, "Add retry to webhook sender", ago(120), approvals: 2, keys: ["ABC-12"]),
            mine("acme/api", 1229, "Move billing jobs to the new queue", ago(25), rollup: "PENDING", review: "REVIEW_REQUIRED",
                 mergeState: "DIRTY", approvals: 1, keys: ["ABC-15"]),
            mine("acme/web", 881, "Fix date picker in Safari", ago(1500), base: "develop", rollup: "FAILURE",
                 review: "CHANGES_REQUESTED", mergeState: "BLOCKED"),
            mine("acme/infra", 77, "Bump the Terraform provider to 5.2 and move every module to the new state backend", ago(180),
                 review: "REVIEW_REQUIRED", mergeState: "BLOCKED", approvals: 1),
            mine("acme/web", 876, "Cache feature flags per request", ago(360), mergeState: "BEHIND", approvals: 2),
            // Its reasons wrap under the subtitle in a narrow row (D66).
            mine("acme/billing", 412, "Split invoice totals by tax region", ago(50), base: "staging", rollup: "FAILURE",
                 review: "CHANGES_REQUESTED", mergeState: "DIRTY"),
            mine("acme/api", 1240, "Try a new search index", ago(7200), draft: true, rollup: nil, review: "REVIEW_REQUIRED",
                 keys: ["ABC-21"]),
        ]
        let candidates = [
            theirs("acme/api", 1251, "Add audit log export", "bob", ago(40), rollup: "SUCCESS"),
            theirs("acme/web", 890, "Fix typo in onboarding copy", "carol", ago(60)),
            theirs("acme/web", 893, "Draft the new pricing page", "carol", ago(300), draft: true),
        ]
        return GitHubData.Snapshot(user: user, prs: prs, approveCandidates: candidates)
    }

    /// The details of an open row (PRS-9), from the PR's CI and review decision.
    static func details(_ pr: PullRequest) -> PRDetails {
        func check(_ name: String, _ run: Int) -> PRDetails.Check {
            .init(name: name, url: URL(string: "https://github.com/\(pr.repo)/actions/runs/\(run)"))
        }
        var d = PRDetails(headOid: pr.headOid, unresolvedThreads: pr.number == 881 ? 2 : pr.unresolvedThreads)
        switch pr.ci {
        case .failing: (d.failed, d.passed) = ([check("unit-tests", 1), check("e2e (safari)", 2)], 11)
        case .pending: (d.running, d.passed) = ([check("build", 3), check("integration", 4)], 6)
        case .passing: d.passed = 12
        case .none: break
        }
        switch pr.reviewDecision {
        case "CHANGES_REQUESTED": d.reviews = [.init(login: "bob", state: "CHANGES_REQUESTED"), .init(login: "carol", state: "PENDING")]
        case "APPROVED": d.reviews = [.init(login: "bob", state: "APPROVED"), .init(login: "carol", state: "APPROVED")]
        default: d.reviews = (pr.approvals > 0 ? [.init(login: "bob", state: "APPROVED")] : []) + [.init(login: "carol", state: "PENDING")]
        }
        return d
    }

    static func removeStore() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: store.path + suffix) }
    }

    /// Live passes for Activity: one with a merge, approvals and skips; one with only skips; one that failed; two in a row
    /// with only skips, which share one section; one from yesterday. And one dry run.
    static func seed(_ s: ActionStore, now: Date) throws {
        let snap = snapshot(now: now)
        let merged = mine("acme/api", 1220, "Add rate limits to the export API", now, approvals: 2, keys: ["ABC-9"])
        let older = mine("acme/web", 860, "Remove the old checkout flow", now, approvals: 1)
        var c = config
        c.approve.enabled = true
        let skips = Pass.plan(snap, config: c).filter { if case .skip = $0 { true } else { false } }
        func pass(_ minutesAgo: Double, _ trigger: PassTrigger, dryRun: Bool = false, error: String? = nil, _ actions: [Pass.Action]) throws {
            let at = now.addingTimeInterval(-minutesAgo * 60)
            let id = try s.beginPass(source: .app, trigger: trigger, dryRun: dryRun, at: at)
            for a in actions { try s.insert(a.record(passID: id, error: nil, at: at.addingTimeInterval(2), dryRun: dryRun)) }
            try s.finishPass(id, at: at.addingTimeInterval(3), error: error)
        }
        try pass(1500, .schedule, [.merge(older, arguments: [])] + skips)
        try pass(80, .dryRun, dryRun: true, Pass.plan(snap, config: c, includeOff: true))
        try pass(43, .schedule, skips)
        try pass(33, .schedule, skips)
        try pass(23, .runNow, error: "gh: HTTP 502 from api.github.com. The next pass runs in 10 min.", [])
        try pass(13, .schedule, skips)
        try pass(3, .schedule, [.merge(merged, arguments: []), .approve(snap.approveCandidates[0]), .approve(snap.approveCandidates[1])]
                 + skips)
        try seedMerged(s, now: now)
        try seedEvents(s, now: now)
    }

    private static func seedEvents(_ s: ActionStore, now: Date) throws {
        guard workflow != .empty else { return }
        let c = config
        func queue(_ pr: PullRequest, at: Date) throws -> EventNotice? {
            for change in Events.changes(prs: [], merges: [(pr, nil)], config: c, at: at) { try s.apply(change, at: at) }
            return try s.pendingEvents().last { $0.number == pr.number }
        }
        let hourAgo = now.addingTimeInterval(-3600)
        if let sent = try queue(mine("acme/api", 1220, "Add rate limits to the export API", hourAgo), at: hourAgo) {
            try s.eventSent(sent, at: hourAgo)
        }
        switch workflow {
        case .error:
            let at = now.addingTimeInterval(-600)
            if let n = try queue(mine("acme/web", 860, "Remove the old checkout flow", at), at: at) {
                for _ in 1...Events.maxTries {
                    _ = try s.eventFailed(n, error: "status 1: There is no bot named Bulder on this computer (its bots: Builder, Reviewer).", at: n.at)
                }
            }
        case .orcaOff:
            for (n, t) in [(1229, "Move billing jobs to the new queue"), (881, "Fix date picker in Safari")] {
                _ = try queue(mine(n == 881 ? "acme/web" : "acme/api", n, t, now), at: now)
            }
        case .normal, .empty: break
        }
    }

    /// 142 merges in the last 90 days over 10 repos, for Merged. The record covers 400 days and was fetched now, so the
    /// page fetches nothing.
    private static func seedMerged(_ s: ActionStore, now: Date) throws {
        let repos = [("acme/api", 48), ("acme/web", 30), ("acme/infra", 19), ("acme/billing", 15), ("acme/mobile", 12),
                     ("acme/docs", 5), ("acme/search", 4), ("acme/auth", 4), ("acme/data", 3), ("acme/design", 2)]
        let titles = ["Add retry to webhook sender", "Fix date picker in Safari", "Bump Terraform provider to 5.1",
                      "Cache feature flags per request", "Move billing jobs to the new queue", "Remove the old checkout flow",
                      "Add rate limits to the export API", "Update the README badges"]
        // A fixed sequence, so each launch shows the same data.
        var state: UInt64 = 42
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var prs: [MergedPR] = []
        for (repo, count) in repos {
            for i in 0..<count {
                let number = 100 + i * 3 + next(3)
                let mergedAt = now.addingTimeInterval(-Double(next(90 * 24)) * 3600 - 600)
                let open = Double(1 + next(96)) * 3600
                prs.append(MergedPR(repo: repo, number: number, title: titles[next(titles.count)],
                                    url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                                    createdAt: mergedAt.addingTimeInterval(-open), mergedAt: mergedAt))
            }
        }
        try s.saveMerged(prs, covering: DateInterval(start: now.addingTimeInterval(-400 * 86_400), end: now), at: now)
    }

    /// After launch: opens the scene's page through the same menu command as the user (the View menu).
    @MainActor static func start(_ model: AutoGitModel) {
        guard isOn else { return }
        switch argument("--demo-appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        guard let scene, let page else { return }
        if scene == dryRunScene { model.dryRun.run() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                guard let key = page.key,
                      let (menu, index) = menuItem(String(key.character), in: NSApp.mainMenu) else {
                    showAlert("Demo Scene Not Opened", "No menu item opens \(scene).")
                    return
                }
                menu.performActionForItem(at: index)
                model.window.page = page
            }
        }
        // The list states that a check needs and cannot click to (no Accessibility for the terminal).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated { listState(page, model) }
        }
    }

    /// `--demo-scope dry-runs` (Activity), `--demo-open` (every fold line open), `--demo-select <n>` and
    /// `--demo-hover <n>` (the nth visible row), `--demo-search <text>`, `--demo-size <width>x<height>` (the window; else 880 x 560),
    /// `--demo-details` (the selected row opens, PRS-9).
    /// `--demo-merged-repo <n>` (Merged: the nth repo row, from 0, is the filter).
    @MainActor private static func listState(_ page: Page, _ model: AutoGitModel) {
        if argument("--demo-scope") == "dry-runs" { model.activity.scope = .dryRuns }
        if page == .merged, let n = argument("--demo-merged-repo").flatMap(Int.init) {
            let repos = model.merged.stats.repos
            if repos.indices.contains(n), let name = repos[n].repo { model.merged.repo = name }
        }
        // The first window size unless asked: AppKit keeps the last size, so screenshots would differ between runs.
        let size = argument("--demo-size")?.split(separator: "x").compactMap { Double($0) } ?? []
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowModel.id) == true }?
            .setContentSize(size.count == 2 ? NSSize(width: size[0], height: size[1]) : NSSize(width: 880, height: 560))
        let lists: [Page: (PRListState, [PRSection])] = [
            .myPRs: (model.window.myPRs, PRList.myPRs(model.prs.prs, config: model.prs.config)),
            .activity: (model.window.activity, ActivityPage.sections(model.activity, model.dryRun)),
        ]
        guard let (list, sections) = lists[page] else { return }
        // Open: every fold line that is closed at first (Not approved, Not merged), and every section that is folded at
        // first (skip-only passes).
        if args.contains("--demo-open") {
            list.toggledFolds = Set(sections.flatMap { $0.folds.filter { !$0.open }.map(\.id) })
            list.toggled = Set(sections.filter(\.folded).map(\.id))
        }
        if let text = argument("--demo-search") { list.query = text }
        let rows = list.visibleRows(PRSection.search(sections, list.query))
        if let n = argument("--demo-select").flatMap(Int.init), rows.indices.contains(n) { list.selection = rows[n].id }
        if let n = argument("--demo-hover").flatMap(Int.init), rows.indices.contains(n) { list.hovered = rows[n].id }
        if args.contains("--demo-details") { list.openDetails = list.selection }
    }

    private static var args: [String] { CommandLine.arguments }

    /// The Command-key item with this key equivalent, in the menu or its submenus.
    @MainActor static func menuItem(_ key: String, in menu: NSMenu?) -> (NSMenu, Int)? {
        guard let menu else { return nil }
        for (i, item) in menu.items.enumerated() {
            if item.keyEquivalent == key && item.keyEquivalentModifierMask == .command { return (menu, i) }
            if let found = menuItem(key, in: item.submenu) { return found }
        }
        return nil
    }

    private static func mine(_ repo: String, _ number: Int, _ title: String, _ updated: Date, base: String = "dev", draft: Bool = false,
                             rollup: String? = "SUCCESS", review: String? = "APPROVED", mergeState: String = "CLEAN",
                             approvals: Int = 0, keys: [String] = []) -> PullRequest {
        PullRequest(repo: repo, number: number, title: title, url: URL(string: "https://github.com/\(repo)/pull/\(number)")!, base: base,
                    isDraft: draft, updatedAt: updated, reviewDecision: review, approvals: approvals, rollupState: rollup,
                    linearKeys: keys, headOid: "0000000", mergeStateStatus: mergeState, unresolvedThreads: 0, labels: [],
                    defaultMergeMethod: "SQUASH")
    }

    private static func theirs(_ repo: String, _ number: Int, _ title: String, _ author: String, _ updated: Date, draft: Bool = false,
                               rollup: String? = nil) -> ApproveCandidate {
        ApproveCandidate(number: number, url: URL(string: "https://github.com/\(repo)/pull/\(number)")!, repo: repo, author: author,
                         isDraft: draft, base: "dev", rollupState: rollup, title: title, updatedAt: updated)
    }
}
