import AppKit
import AutoGitCore

/// Demo mode, for screenshots and UI checks with no user and no real data. `--demo` shows fixed placeholder data (owner
/// acme; alice is the user, bob and carol are teammates), runs no `gh`, writes nothing to GitHub, and reads or saves no
/// real data or settings: the record is a new placeholder file in the temp folder, and the settings are not read.
/// `--demo-scene <my-prs|activity|merged>` opens the Rounds window at that page after launch; it stays open.
/// `--demo-scene dry-run` opens Activity and runs a dry run, which is its first section.
/// `--demo-activity normal|busy|quiet` sets today in Activity (default normal): busy has failures, quiet nothing new.
/// The settings pages are scenes of Rounds: `settings-house-rules`, `settings-auto-approve`, `settings-auto-merge`,
/// `settings-workflow`. `--demo-workflow normal|error|orca-off|empty` sets the state of the Workflow page (normal when
/// missing): two owners with a sent notice, a notice with no more tries, Orca not running with two notices that wait, or
/// no owner. `window-prs` has the state `error`, so Last Call shows the notice with no more tries.
/// `--demo-review approve|bot|no-bot` turns Auto Review on: it approves, asks a bot, or needs a bot.
/// `--demo-key` lets the demo window take focus, so a check sees the active window's look (the toolbar and title draw
/// differently while it is key). It takes the focus from the user's app: use it only while the user is idle.
/// `--demo-active-rows` draws a selected row as in an active window, with no focus change.
/// `--demo-appearance light|dark` sets the appearance (`-AppleInterfaceStyle Light` does not override a dark system).
enum Demo {
    static let isOn = CommandLine.arguments.contains("--demo")
    static let activeRows = isOn && CommandLine.arguments.contains("--demo-active-rows")
    /// One record for each process, so parallel demo copies do not replace each other's open file.
    static let store = store(of: getpid(), in: FileManager.default.temporaryDirectory)
    static let user = GitHubUser(login: "alice", avatarURL: nil)

    private static var scene: String? { argument("--demo-scene") }
    /// Rounds has its own demo scenes. House Rules shows in a demo only for one of its pages (a list page or a
    /// settings page), or for the scene of the session window with its pull requests (`window-prs`).
    /// `--demo-house-rules` turns it on in every other scene: the Tickets and Notifications pages have rows that show
    /// only while it is on (WIN-4).
    static var showsAutoGit: Bool {
        let settings = scene.map { $0.hasPrefix("settings-") && AutoGitSettingsPage(rawValue: String($0.dropFirst("settings-".count))) != nil }
        return isOn && (page != nil || settings == true || scene == "window-prs"
                        || CommandLine.arguments.contains("--demo-house-rules"))
    }

    private static let dryRunScene = "dry-run"
    private static var page: Page? { scene == dryRunScene ? .activity : scene.flatMap(Page.init(rawValue:)) }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        return args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    enum Workflow: String { case normal, error, orcaOff = "orca-off", empty }
    static var workflow: Workflow { argument("--demo-workflow").flatMap(Workflow.init) ?? (scene == "window-prs" ? .error : .normal) }
    /// `--demo-state running|pass|failed|sign-in|stopped-failed`: a started Automation, the same while a pass runs, after a pass that
    /// failed, or with no gh login; or a stopped one after a pass that failed. Else it is stopped. A demo runs no pass.
    enum State: String { case running, pass, failed, signIn = "sign-in", stopped, stoppedFailed = "stopped-failed" }
    static let state: State? = isOn ? argument("--demo-state").flatMap(State.init) ?? .stopped : nil
    private enum Review: String { case approve, bot, noBot = "no-bot" }
    private static var review: Review? { argument("--demo-review").flatMap(Review.init) }
    static var orca: Orca.State { workflow == .orcaOff ? .notRunning : .running }
    /// The Workflow page opens the Edit Owner sheet of its first route, or Add Owner when it has none.
    static let editsRoute = isOn && CommandLine.arguments.contains("--demo-edit")
    /// The first purpose is as long as a real one, so the sheet shows how a long purpose wraps.
    static let bots = [Orca.Bot(name: "Builder", specialty: "Runs the ticket work of acme: it picks up each ticket, opens the PR, "
                                    + "follows CI and the reviews, and asks the owner only when a decision is needed."),
                       Orca.Bot(name: "Reviewer", specialty: "Reviews the PRs of the side projects.")]

    enum Activity: String { case normal, busy, quiet }
    /// So that a part of the seeded day is new.
    static var visit: ActivityVisit { ActivityVisit(defaults: nil, since: Date().addingTimeInterval(-8400)) }

    /// Approve is off without `--demo-review`, so a dry run shows its note and grey marks; merge is on.
    static var config: ConfigFields {
        var c = ConfigFields()
        c.approve.enabled = review != nil
        c.approve.reviewer = switch review {
        case .bot: "bot:Reviewer"
        case .noBot: ApproveSettings.noBot
        case .approve, nil: ""
        }
        // More than one line of names, also in the default window.
        c.approve.authors = ["bob", "carol", "frank-miller", "grace-h", "heidi", "ivan-petrov", "judy-alvarez", "mallory-w"]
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
            mine("acme/web", 895, "Show the plan name on the billing page", ago(15), rollup: "PENDING", mergeState: "BLOCKED", approvals: 2, keys: ["ABC-18"]),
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

    static func store(of pid: pid_t, in folder: URL) -> URL { folder.appending(path: "auto-git-demo-\(pid).sqlite") }

    /// Removes the records of this process id and of the demos that no longer run. At the start and not at quit, because
    /// scripts end a demo with a signal. A record of a process that still runs stays.
    static func removeOldStores(in folder: URL = FileManager.default.temporaryDirectory) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            // The prefix first: the regex is slow over a large temp folder.
            guard name.hasPrefix("auto-git-demo-"), let match = name.wholeMatch(of: /auto-git-demo-(\d+)\.sqlite(-wal|-shm)?/), let pid = pid_t(match.1),
                  pid == getpid() || (kill(pid, 0) == -1 && errno == ESRCH) else { continue }
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// A pass each 10 minutes of the last 36 hours, and one dry run. The last pass skips as many PRs as a real one.
    static func seed(_ s: ActionStore, now: Date, activity: Activity = argument("--demo-activity").flatMap(Activity.init) ?? .normal) throws {
        func at(_ step: Int) -> Date { now.addingTimeInterval(-360 - Double(step) * 600) }
        func merge(_ repo: String, _ n: Int, _ title: String) -> Pass.Action { .merge(mine(repo, n, title, now), arguments: []) }
        func review(_ repo: String, _ n: Int, _ title: String, _ author: String, _ paths: [String] = []) -> Pass.Action {
            .review(theirs(repo, n, title, author, now), reviewer: "bot:Checker", reasons: paths.map { "changes \($0)" })
        }
        func skip(_ repo: String, _ n: Int, _ title: String, _ reason: String, _ author: String = "merge") -> Pass.Action {
            .skip(url: URL(string: "https://github.com/\(repo)/pull/\(n)")!, who: author, reason: reason, title: title)
        }
        let billing = merge("acme/api", 1262, "Move the billing jobs to the new queue")
        // By the number of passes before the last one: from now back, then yesterday.
        var done: [Int: [Pass.Action]] = [
            2: [merge("acme/api", 1248, "Retry webhook deliveries with a growing delay")],
            3: [review("acme/api", 1251, "Fix the sort order of the contact list when two names are the same", "dana")],
            11: [merge("acme/web", 880, "Show the invoice date in the export, in the time zone of the company and not of the server that writes the file")],
            31: [review("acme/api", 1243, "Store the time of the last message in one column", "erin", ["migrations/0042_last_message.sql"])],
            34: [merge("acme/infra", 71, "Use the shared runner image for every build")],
        ]
        switch activity {
        case .normal: break
        case .quiet: done = [:]
        case .busy:
            done[0] = [billing]
            done[1] = [billing, merge("acme/web", 891, "Keep the filter when the user goes back to the list"),
                       review("acme/api", 1260, "Add the missing index to the message table", "dana", ["migrations/0043_message_index.sql"])]
            done[5] = [review("acme/api", 1259, "Check the size of an upload before the scan", "erin")]
            done[12] = [review("acme/web", 889, "Say which field is wrong in the import error", "erin")]
        }
        done[127] = [merge("acme/api", 1239, "Read the page size from the request")]
        done[136] = [.approve(theirs("acme/web", 872, "Correct two words in the welcome text", "dana", now))]
        done[150] = [merge("acme/infra", 75, "Delete the empty test project")]

        let waiting = activity == .quiet ? [] : [
            skip("acme/api", 1255, "Add an export button to the reports page", "review requested; CI running", "erin"),
            skip("acme/web", 884, "Let an admin change the owner of a shared inbox", "review requested; CI failing", "dana"),
            skip("acme/web", 886, "Remove the unused feature flags of the old billing page", "CI running", "erin"),
        ]
        var others = [skip("acme/api", 1190, "Split the invoice total by tax region", "changes requested; needs approval"),
                      skip("acme/api", 1251, "Fix the sort order of the contact list when two names are the same", "review sent for this commit and base", "dana")]
        for (count, reason) in [(9, "needs approval"), (12, "no Auto Merge into release; needs approval"), (34, "draft")] {
            others += (0..<count).map { skip("acme/billing", 300 + others.count + $0, titles[$0 % titles.count], reason) }
        }

        func pass(_ at: Date, _ trigger: PassTrigger, error: String? = nil, _ actions: [Pass.Action]) throws {
            let id = try s.beginPass(source: .app, trigger: trigger, dryRun: trigger == .dryRun, at: at)
            for a in actions {
                let failed: String? = if case .merge(let pr, _) = a, pr.number == 1262 { "GraphQL: Head branch was modified. Review and try the merge again." } else { nil }
                try s.insert(a.record(passID: id, error: failed, at: at.addingTimeInterval(2), dryRun: trigger == .dryRun))
                if case .review(let pr, let reviewer, let reasons, _) = a, trigger != .dryRun {
                    try seedReview(s, pr, reviewer, reasons, at: at)
                }
            }
            try s.finishPass(id, at: at.addingTimeInterval(3), error: error)
        }
        for step in (0..<216).reversed() {
            if step == 24, activity != .quiet {
                try pass(at(step), .schedule, error: "gh: HTTP 502 from api.github.com", [])
            } else {
                // #1251 has a history: a draft, then CI ran, then its review went out.
                let before = step > 3 && step <= 10 ? [skip("acme/api", 1251, "Fix the sort order of the contact list when two names are the same",
                                                             step > 6 ? "draft" : "CI running", "dana")] : []
                try pass(at(step), step == 3 ? .runNow : .schedule, (done[step] ?? []) + waiting + before + (step == 0 ? others : []))
            }
            if step == 8 {
                var c = config
                c.approve.enabled = true
                try pass(at(step).addingTimeInterval(60), .dryRun, Pass.plan(snapshot(now: now), config: c, includeOff: true))
            }
        }
        if state == .failed || state == .stoppedFailed { try pass(now.addingTimeInterval(-60), .schedule, error: "gh: HTTP 502 from api.github.com", []) }
        try seedMerged(s, now: now)
        try seedEvents(s, now: now)
    }

    /// The notice of a review: sent, but the one of #1259 has no try left.
    private static func seedReview(_ s: ActionStore, _ pr: ApproveCandidate, _ reviewer: String, _ reasons: [String], at: Date) throws {
        try s.apply(Events.review(pr, reviewer: reviewer, reasons: reasons, config: config, at: at), at: at)
        guard let notice = try s.eventNotices().first(where: { $0.repo == pr.repo && $0.number == pr.number }) else { return }
        if pr.number != 1259 { return try s.eventSent(notice, at: at.addingTimeInterval(5)) }
        for _ in 1...Events.maxTries {
            _ = try s.eventFailed(notice, error: "The command to Checker ran longer than 30 seconds.", at: notice.at)
        }
    }

    private static let titles = ["Add retry to webhook sender", "Fix date picker in Safari", "Bump Terraform provider to 5.1",
                                 "Cache feature flags per request", "Move billing jobs to the new queue", "Remove the old checkout flow",
                                 "Add rate limits to the export API", "Update the README badges"]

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
                     ("acme/docs", 5), ("acme/search", 4), ("acme/auth", 4), ("acme/data", 3), ("acme/design", 2),
                     ("acme-labs/customer-notification-delivery", 24)]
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
            }
        }
        // The list states that a check needs and cannot click to (no Accessibility for the terminal).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated { listState(page, model) }
        }
    }

    /// `--demo-scope dry-runs` (Activity), `--demo-open` (every fold line and the last pass open), `--demo-select <n>` and
    /// `--demo-hover <n>` (the nth visible row), `--demo-search <text>`,
    /// `--demo-details` (the selected row opens, PRS-9).
    /// `--demo-merged-repo <n>` (Merged: the nth repo row, from 0, is the filter).
    @MainActor private static func listState(_ page: Page, _ model: AutoGitModel) {
        if argument("--demo-scope") == "dry-runs" { model.activity.scope = .dryRuns }
        if page == .merged, let n = argument("--demo-merged-repo").flatMap(Int.init) {
            let repos = model.merged.stats.repos
            if repos.indices.contains(n), let name = repos[n].repo { model.merged.repo = name }
        }
        let lists: [Page: (PRListState, [PRSection])] = [
            .myPRs: (model.lists.myPRs, PRList.myPRs(model.prs.prs, config: model.prs.config)),
            .activity: (model.lists.activity, ActivityPage.sections(model.activity, model.dryRun)),
        ]
        guard let (list, sections) = lists[page] else { return }
        if args.contains("--demo-open") {
            func lines(_ folds: [PRSection.Fold]) -> [PRSection.Fold] { folds.flatMap { [$0] + lines($0.folds) } }
            let all = lines(sections.flatMap(\.folds)), pass = all.first { $0.passID != nil }
            list.toggledFolds = Set(all.filter { !$0.open && ($0.passID == nil || $0.id == pass?.id) }.map(\.id))
            if let pass { model.activity.open(pass) }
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
