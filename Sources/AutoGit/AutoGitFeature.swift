import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

// Command Line Tools have no SwiftUI macro plugin: no @State, @Entry or #Preview (ADR 0001).
// View state lives in @Observable models that the app owns; views bind them with @Bindable.

/// The House Rules settings pages of the Rounds window (spec 5.4, 8). The raw value is the page's name in a `--demo-scene`
/// (`settings-house-rules`). House Rules owns their names and their forms; Rounds puts them in its sidebar.
/// "House Rules" names the feature and the sidebar section only: the first page is Schedule (D54). Its raw value stays,
/// so no scene and no saved value moves.
public enum AutoGitSettingsPage: String, CaseIterable, Sendable {
    case autoGit = "house-rules", autoApprove = "auto-approve", autoMerge = "auto-merge", workflow

    public var title: String {
        switch self {
        case .autoGit: "Schedule"
        case .autoApprove: "Auto Review"
        case .autoMerge: "Auto Merge"
        case .workflow: "Workflow"
        }
    }

    public var summary: String {
        switch self {
        case .autoGit: "Rounds approves and merges GitHub pull requests on a timer."
        case .autoApprove: "Approves your teammates' PRs that pass the rules, or asks a bot to review them."
        case .autoMerge: "Merges your own PRs when every condition holds."
        case .workflow: "Tells your Orca bots what happens to your PRs."
        }
    }
}

/// House Rules as a part of Rounds: the calls that Rounds makes. The user sees the name House Rules (D52); the code, the
/// user defaults and the files keep the first name, Auto Git. House Rules is off until the user turns it on, on
/// the Schedule page; while it is off, it shows nothing, runs no `gh` and makes no model.
public enum AutoGitFeature {
    /// The user default of the setting "House Rules".
    public static let enabledKey = "autoGitEnabled"

    /// The settings that Quit saves; set when the app model starts.
    @MainActor static weak var settings: SettingsModel?
    /// The visit that Quit ends; set when the app model starts.
    @MainActor static weak var activity: ActivityModel?

    /// Demo mode reads no setting: House Rules is on only when the demo asks for one of its scenes.
    public static var isEnabled: Bool { Demo.isOn ? Demo.showsAutoGit : UserDefaults.standard.bool(forKey: enabledKey) }

    /// `Rounds --house-rules-dry-run`: prints one dry pass and exits. Call it before the app starts.
    public static func runCommandLine() { CLI.runIfAsked() }

    /// After launch: makes the model, so that passes run with no window open, and opens the demo scene.
    @MainActor public static func start() {
        guard isEnabled else { return }
        Demo.start(AutoGitModel.shared)
        AutoGitAttention.noteChange()
    }

    /// Quit does not end the editing of a text field, so a typed value that is valid saves here (SET-6).
    /// Quit also ends a visit of Activity, because the window does not close first.
    @MainActor public static func willTerminate() {
        settings?.commitDrafts()
        activity?.close()
    }

    /// Rounds sets it: opens the Rounds window at the page with this raw value (`Page`, `AutoGitSettingsPage`).
    @MainActor public static var showPage: @MainActor (String) -> Void = { _ in }

    @MainActor public static var myPRsCount: Int { isEnabled ? AutoGitModel.shared.prs.prs.count : 0 }

    /// The switch of a rule, for its tab: Workflow is on while one owner is on. nil for Schedule, and while the settings cannot be read.
    @MainActor public static func isOn(_ page: AutoGitSettingsPage) -> Bool? {
        guard isEnabled, AutoGitModel.shared.settings.loadError == nil else { return nil }
        let fields = AutoGitModel.shared.settings.fields
        return switch page {
        case .autoGit: nil
        case .autoApprove: fields.approve.enabled
        case .autoMerge: fields.merge.enabled
        case .workflow: fields.events.routes.contains(where: \.enabled)
        }
    }

    /// The line under the title of the page Automation: the next and the last pass (WIN-2).
    @MainActor static var pageLine: String? { isEnabled ? AutoGitModel.shared.statusLine.page : nil }

    /// Reads the settings, for the tabs of the rules.
    @MainActor public static func loadRules() { AutoGitModel.shared.settings.load() }

    /// The text of an action that did not start because the user turned House Rules off.
    static let turnedOff = "House Rules was turned off"
}

/// The one connection to the data store (ADR 0002) that the models share. It opens at first use, and again
/// after a failed open.
@MainActor
final class SharedStore: RecordStore {
    let path: URL
    private var store: ActionStore?

    init(path: URL = Paths.store) { self.path = path }

    /// The open store. The first open (at launch) prunes old rows and reports a damaged file that it moved aside.
    func get() throws -> ActionStore {
        if let store { return store }
        // Demo mode starts each launch from a new placeholder record in the temp folder.
        if Demo.isOn { Demo.removeOldStores() }
        let opened = try ActionStore(path: path)
        if Demo.isOn { try Demo.seed(opened, now: Date()) }
        store = opened
        if let moved = opened.movedAside {
            showAlert("Record Was Damaged", "Rounds moved the damaged record to \(moved.path) and started a new one.")
        }
        do {
            try opened.prune(now: Date())
        } catch {
            showAlert("Cannot Prune the Record", "\(path.path): \(error.localizedDescription)")
        }
        return opened
    }

    /// Runs one write; when it fails, shows an alert and returns nil.
    @discardableResult
    func write<T>(_ body: (ActionStore) throws -> T) -> T? {
        do {
            return try body(get())
        } catch {
            showAlert("Cannot Write the Record", "\(path.path): \(error.localizedDescription)")
            return nil
        }
    }
}

/// The scheduler: runs a pass of the approve and merge functions every interval while it is on.
@MainActor @Observable
final class AutoGitModel {
    private static let onKey = "schedulerOn"
    /// Made at first use, which is only while House Rules is on.
    static let shared = AutoGitModel()

    /// On: passes run every interval. Kept across launches; demo mode neither reads nor saves it.
    private(set) var isOn = Demo.isOn ? Demo.state != .stopped && Demo.state != .stoppedFailed : UserDefaults.standard.bool(forKey: AutoGitModel.onKey)
    /// The start of the last live pass; the next pass is due one interval after it.
    private(set) var lastPass: Date?
    private(set) var passRunning = false
    private(set) var summary: PassSummary?
    /// Set when the record cannot be read; the status row shows it in place of the summary.
    private(set) var summaryError: String?
    var intervalMinutes = 10
    var now = Date()
    @ObservationIgnored private let store = SharedStore()
    /// The error of the last live pass, so the same failure posts one notice (NTF-1).
    @ObservationIgnored private var lastPassError: String?
    /// True after a log write failed, so its alert shows once and not once a line, until a write works again.
    @ObservationIgnored private var logFailed = false
    @ObservationIgnored private lazy var sweep = EventSweep(store: store, calls: .init(
        isOn: { !Demo.isOn && AutoGitFeature.isEnabled },
        isStarted: { [unowned self] in isOn },
        settings: { loadConfig().0 },
        orca: { [unowned self] program in
            let orca = await Orca.state(program: program, env: GitHub.environment)
            workflow.orca = orca
            return orca
        },
        mergeCommit: { p in
            guard let gh = GitHub.ghPath() else { return nil }
            return (try? await GitHub.read(gh, Events.mergeCommitArguments(p))).flatMap(Events.mergeCommit)
        },
        send: { await Events.send($0, command: $1, env: GitHub.environment, isolation: MainActor.shared) },
        log: { [unowned self] in log($0, $1) }))
    let dryRun: DryRunModel
    let prs: PRsModel
    let activity: ActivityModel
    let merged: MergedModel
    let workflow: WorkflowModel
    let settings = SettingsModel()
    /// Kept while the window is closed.
    let lists = (myPRs: PRListState(), activity: PRListState())

    init() {
        AutoGitFeature.settings = settings
        Notifier.start()
        activity = ActivityModel(store: store)
        AutoGitFeature.activity = activity
        dryRun = DryRunModel(store: store, activity: activity)
        prs = PRsModel(store: store)
        settings.onStagingPauseChange = { [weak prs] in prs?.config.merge = $0 }
        merged = MergedModel(store: store)
        workflow = WorkflowModel(store: store)
        do {
            lastPass = try store.get().lastLivePassStart()
        } catch {
            summaryError = error.localizedDescription
        }
        refreshSummary()
        workflow.sendEvents = { [weak self] in self?.sendEvents() }
        activity.retries = { [weak self] in
            if Demo.isOn { return [.merge, .approve] }
            return self.map { Self.retries(isOn: $0.isOn, loadConfig().0) } ?? []
        }
        // The failed notices of Last Call show from launch.
        workflow.reload()
        Task { while true { await tick(); try? await Task.sleep(for: .seconds(30)) } }
        // After sleep the 30 s tick may be late; check at once whether a pass or a refresh is overdue.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    /// The failed actions that a later pass tries again.
    static func retries(isOn: Bool, _ c: ConfigFields) -> Set<ActionRecord.Kind> {
        guard isOn else { return [] }
        let approves = Pass.approveRuns(c.approve, includeOff: false) && c.approve.reviewer.isEmpty
        return Set((c.merge.enabled ? [.merge] : []) + (approves ? [.approve] : []))
    }

    /// The state and the last pass, for each place that shows them (`AutoGitStateLine`; ATT-3, WIN-2, D53).
    var statusLine: StatusLine {
        StatusLine(isOn: isOn, passRunning: passRunning || Demo.state == .pass, due: Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes), now: now,
                   problem: prs.github?.statusWarning, needsUser: prs.github?.blocksJob ?? false, recordError: summaryError, last: summary)
    }

    /// Start from Stopped asks first (JOB-1, D53): a pass approves and merges real PRs, so the alert says what the first
    /// pass does with the current settings. Dry Run First shows the same pass with no writes, and the state stays Stopped.
    /// `opened` runs only when Dry Run First opened the Rounds window.
    func askToStart(opened: () -> Void = {}) {
        while true {
            let (config, error) = loadConfig()
            let text = error.map { "\($0)\n\nNo pass runs until Rounds can read its settings." } ?? StartPlan.text(config)
            switch confirm("Start Automation?", text, button: "Start", second: "Dry Run First") {
            case .action:
                if loadConfig() != (config, error) { continue }
                start()
            case .second:
                runDryRun()
                opened()
            case .cancel: break
            }
            return
        }
    }

    /// Only `askToStart` calls it: the user confirmed the start.
    private func start() {
        isOn = true
        if !Demo.isOn { UserDefaults.standard.set(true, forKey: Self.onKey) }
        runNow()
    }

    func stop() {
        isOn = false
        if !Demo.isOn { UserDefaults.standard.set(false, forKey: Self.onKey) }
        activity.reloadIfShown()
    }

    /// The Dry Run command: runs one dry run and opens Activity, where it is the first section (D55).
    func runDryRun() {
        dryRun.run()
        show(.activity)
    }

    func show(_ page: Page) { AutoGitFeature.showPage(page.rawValue) }

    func runNow() {
        Task { await pass(.runNow) }
    }

    private func tick() async {
        // Turned off by the user: no pass and no fetch until it is on again.
        guard AutoGitFeature.isEnabled else { return }
        now = Date()
        intervalMinutes = loadConfig().0.intervalMinutes
        if isOn && now >= Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes) { await pass(.schedule) }
        // The auto refresh (PRS-3).
        await prs.refresh(olderThan: 300)
    }

    /// Why no write of a pass can start now (GEN-2, JOB-8); nil while House Rules is on and started.
    private var off: String? {
        !AutoGitFeature.isEnabled ? AutoGitFeature.turnedOff : isOn ? nil : "House Rules was stopped"
    }

    /// One live pass: approve and merge, each action to the record and the log. Two passes never overlap.
    private func pass(_ trigger: PassTrigger) async {
        // Demo mode never writes to GitHub.
        guard !passRunning, !Demo.isOn, AutoGitFeature.isEnabled else { return }
        passRunning = true
        defer { passRunning = false; now = Date() }
        let started = Date()
        lastPass = started
        // A pass that cannot write its record does not run; the alert names the cause.
        guard let passID = store.write({ try $0.beginPass(source: .app, trigger: trigger, dryRun: false, at: started) }) else { return }
        var change = (before: prs.prs, after: prs.prs, done: Notice.Done())
        let error = await actions(trigger, passID: passID, started: started, change: &change)
        store.write { try $0.finishPass(passID, at: Date(), error: error) }
        // Also after a pass that could not fetch: the command does not need GitHub.
        sendEvents()
        // One notice for the fetch and the actions of the pass (NTF-1).
        // The same error as the pass before (offline, after a wake) is not news again, and no error is after Stop.
        let news = off == nil ? error : nil
        Notifier.post(Notice.summary(before: change.before, after: change.after, done: change.done,
                                     error: GitHubState.isSameError(news, lastPassError) ? nil : news))
        lastPassError = news
        refreshSummary()
    }

    /// The work of one pass. Returns the error that stopped it before any action. `change` gets the PRs before and after
    /// the fetch and the actions done, for the notice.
    private func actions(_ trigger: PassTrigger, passID: Int64, started: Date,
                         change: inout (before: [PullRequest], after: [PullRequest], done: Notice.Done)) async -> String? {
        let (config, configError) = loadConfig()
        if let configError {
            // A scheduled pass does not take the focus: its notice and the red menu dot show the error (GEN-3).
            if trigger == .runNow { showAlert("Pass Not Run", configError) }
            return configError
        }
        let f = await GitHub.fetch(config: config, withApprove: Pass.approveRuns(config.approve, includeOff: false), bodies: prs.bodies)
        change.before = prs.noticeBase
        prs.apply(f, config: config, notify: false)
        change.after = f.snapshot?.prs ?? change.before
        guard let snap = f.snapshot, let gh = f.gh else {
            let text = f.failure
            log(started, "error \(text)")
            return text
        }
        // Each action goes to the record as soon as it is done, so a crash or quit mid-pass loses none. A failed record
        // write (alerted) stops the pass.
        let stopped = await Pass.run(snap, config: config, store: store, settings: loadConfig,
                                     off: { self.off }, sending: { self.sweep.sending },
                                     write: { await GitHub.write(gh, $0) }) { action, err in
            let r = action.record(passID: passID, error: err, at: Date(), dryRun: false)
            change.done.add(action, error: err)
            // Skips stay in the record only: they were most of the log's lines (JOB-6).
            if case .skip = action {} else {
                log(started, err.map { "error \(r.url?.absoluteString ?? ""): \($0)" } ?? action.line(done: true))
            }
            guard store.write({ try $0.insert(r) }) != nil else { return false }
            refreshSummary()
            if case .merge(let pr, _) = action, err == nil {
                guard store.write({ try $0.markMerged(repo: pr.repo, number: pr.number, at: Date()) }) != nil else { return false }
                // No second fetch after a merge (D19).
                prs.prs.removeAll { $0.url == pr.url }
            }
            // At once, so a quit later in the pass does not lose the event of a merge that is done.
            if case .merge(let pr, _) = action {
                queueEvents(Events.changes(prs: [], merges: [(pr, err)], config: config, at: Date()))
            }
            return true
        }
        // A PR that merged had no block, so it gets no blocked event here. After Stop, the next pass finds the blocks.
        if off == nil { queueEvents(Events.changes(prs: snap.prs, merges: [], config: config, at: Date())) }
        store.write { try $0.clearBlockedEvents(open: snap.prs) }
        return stopped
    }

    /// A merge or close that the user asked for in My PRs (PRS-8). It runs as its own pass with trigger `manual`, so it
    /// is in the record, the log and Activity like a pass's actions, but it does not move the schedule (JOB-4).
    func manual(_ action: Pass.Action) async {
        let (pr, args, failure, progress): (PullRequest, [String], String, String)
        switch action {
        case .merge(let p, let a): (pr, args, failure, progress) = (p, a, "Could Not Merge the PR", "Merging…")
        case .close(let p): (pr, args, failure, progress) = (p, Pass.closeArguments(p), "Could Not Close the PR", "Closing…")
        case .approve, .review, .skip: return
        }
        guard let gh = GitHub.ghPath() else {
            showAlert(failure, "\(GitHubState.notFoundText).")
            return
        }
        let started = Date()
        guard let passID = store.write({ try $0.beginPass(source: .app, trigger: .manual, dryRun: false, at: started) }) else { return }
        // The row shows the action until gh ends (NTF-2).
        prs.busy[pr.url] = progress
        let err = await GitHub.write(gh, args)
        prs.busy[pr.url] = nil
        let r = action.record(passID: passID, error: err, at: Date(), dryRun: false)
        log(started, err.map { "error \(pr.url.absoluteString): \($0)" } ?? action.line(done: true))
        store.write { try $0.insert(r) }
        if err == nil, case .merge = action { store.write { try $0.markMerged(repo: pr.repo, number: pr.number, at: Date()) } }
        store.write { try $0.finishPass(passID, at: Date(), error: nil) }
        if case .merge = action, err != AutoGitFeature.turnedOff {
            queueEvents(Events.changes(prs: [], merges: [(pr, err)], config: loadConfig().0, at: Date()))
            sendEvents()
        }
        activity.reloadIfShown()
        if let err {
            showAlert(failure, Pass.shown(err))
        } else {
            // The PR leaves My PRs at once; the next fetch confirms it (D19).
            prs.prs.removeAll { $0.url == pr.url }
            // The result as a notice, as a pass's (NTF-1); a failure has the alert.
            var done = Notice.Done()
            done.add(action, error: nil)
            Notifier.post(Notice.summary(before: [], after: [], done: done))
        }
    }

    private func queueEvents(_ events: [EventChange]) {
        store.write { s in for e in events { try s.apply(e, at: Date()) } }
    }

    /// Sends pending notices in a new task. Activity loads before (for Send Again) and after (a queued review is sent).
    private func sendEvents() {
        activity.reloadIfShown()
        Task {
            await sweep.run()
            workflow.reload()
            activity.reloadIfShown()
        }
    }

    /// The menu summary: the counts of the last live pass in the record.
    private func refreshSummary() {
        do {
            summary = try store.get().lastLivePass()
            summaryError = nil
        } catch {
            summaryError = error.localizedDescription
        }
    }

    /// Appends one line of a pass to the text log.
    private func log(_ started: Date, _ line: String) {
        let text = "\(Pass.stamp(started)) \(line)\n"
        do {
            if !FileManager.default.fileExists(atPath: Paths.log.path) {
                try Data().write(to: Paths.log)
            }
            let h = try FileHandle(forWritingTo: Paths.log)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data(text.utf8))
            logFailed = false
        } catch {
            if !logFailed { showAlert("Cannot Write the Log", "\(Paths.log.path): \(error.localizedDescription)") }
            logFailed = true
        }
    }
}

/// The View menu's pages: each opens the Rounds window at its page.
public struct AutoGitCommands: Commands {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    public init() {}

    public var body: some Commands {
        CommandGroup(before: .sidebar) {
            if Demo.isOn ? Demo.showsAutoGit : stored {
                ForEach(Page.allCases) { page in
                    Button(page.title) { AutoGitModel.shared.show(page) }.keyboardShortcut(page.key.map { KeyboardShortcut($0) })
                }
                Divider()
            }
        }
    }
}
