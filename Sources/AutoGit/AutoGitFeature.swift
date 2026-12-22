import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

// Command Line Tools have no SwiftUI macro plugin: no @State, @Entry or #Preview (ADR 0001).
// View state lives in @Observable models that the app owns; views bind them with @Bindable.

/// The House Rules pages of Rounds Settings (spec 5.4, 8). The raw value is the page's name in a `--demo-scene`
/// (`settings-house-rules`). House Rules owns their names and their forms; Rounds puts them in its Settings sidebar.
/// "House Rules" names the feature and the sidebar section only: the first page is Schedule (D54). Its raw value stays,
/// so no scene and no saved value moves.
public enum AutoGitSettingsPage: String, CaseIterable, Sendable {
    case autoGit = "house-rules", autoApprove = "auto-approve", autoMerge = "auto-merge", workflow

    public var title: String {
        switch self {
        case .autoGit: "Schedule"
        case .autoApprove: "Auto Approve"
        case .autoMerge: "Auto Merge"
        case .workflow: "Workflow"
        }
    }

    public var symbol: String {
        switch self {
        case .autoGit: "timer"
        case .autoApprove: "checkmark.circle"
        case .autoMerge: "arrow.triangle.merge"
        case .workflow: "paperplane"
        }
    }

    public var summary: String {
        switch self {
        case .autoGit: "House Rules approves and merges GitHub pull requests on a timer."
        case .autoApprove: "Approves your teammates' PRs that pass the rules."
        case .autoMerge: "Merges your own PRs when every condition holds."
        case .workflow: "Tells your Orca bots what House Rules did with your PRs."
        }
    }
}

/// House Rules as a part of Rounds: the calls that Rounds makes. The user sees the name House Rules (D52); the code, the
/// user defaults and the files keep the first name, Auto Git. House Rules is off until the user turns it on in Rounds
/// Settings; while it is off, it shows nothing, runs no `gh` and makes no model.
public enum AutoGitFeature {
    /// The user default of the setting "House Rules".
    public static let enabledKey = "autoGitEnabled"

    /// The settings that Quit saves; set when the app model starts.
    @MainActor static weak var settings: SettingsModel?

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
    @MainActor public static func willTerminate() { settings?.commitDrafts() }

    /// Rounds sets it: selects a page of Rounds Settings. The caller then opens the Settings window.
    @MainActor public static var selectSettingsPage: @MainActor (AutoGitSettingsPage) -> Void = { _ in }

    /// The text of an action or a pass that stopped because the user turned House Rules off.
    static let turnedOff = "House Rules was turned off"
}

/// The one connection to the data store (ADR 0002) that the models share. It opens at first use, and again
/// after a failed open.
@MainActor
final class SharedStore {
    private var store: ActionStore?

    /// The open store. The first open (at launch) prunes old rows and reports a damaged file that it moved aside.
    func get() throws -> ActionStore {
        if let store { return store }
        // Demo mode starts each launch from a new placeholder record in the temp folder.
        if Demo.isOn { Demo.removeStore() }
        let opened = try ActionStore(path: Paths.store)
        if Demo.isOn { try Demo.seed(opened, now: Date()) }
        store = opened
        if let moved = opened.movedAside {
            alertLater("Record Was Damaged", "House Rules moved the damaged record to \(moved.path) and started a new one.")
        }
        do {
            try opened.prune(now: Date())
        } catch {
            alertLater("Cannot Prune the Record", "\(Paths.store.path): \(error.localizedDescription)")
        }
        return opened
    }

    /// Runs one write; when it fails, shows an alert and returns nil.
    @discardableResult
    func write<T>(_ body: (ActionStore) throws -> T) -> T? {
        do {
            return try body(get())
        } catch {
            alertLater("Cannot Write the Record", "\(Paths.store.path): \(error.localizedDescription)")
            return nil
        }
    }

    /// NSApp is nil while the app starts, so the alert waits for the run loop.
    private func alertLater(_ title: String, _ message: String) {
        DispatchQueue.main.async { showAlert(title, message) }
    }
}

/// The scheduler: runs a pass of the approve and merge functions every interval while it is on.
@MainActor @Observable
final class AutoGitModel {
    private static let onKey = "schedulerOn"
    /// Made at first use, which is only while House Rules is on.
    static let shared = AutoGitModel()

    /// On: passes run every interval. Kept across launches; demo mode neither reads nor saves it.
    private(set) var isOn = Demo.isOn ? false : UserDefaults.standard.bool(forKey: AutoGitModel.onKey)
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
    /// One task sends the event notices; a call while it runs sets `sendAgain`, and the task sweeps once more.
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var sendAgain = false
    /// The `EventNotice.id` that the sweep sends right now, so a pass does not drop its row.
    @ObservationIgnored private var inFlight: String?
    /// The last log line about reviews that wait, so the same line is not logged at each sweep.
    @ObservationIgnored private var waitingLine: String?
    let dryRun: DryRunModel
    let prs: PRsModel
    let activity: ActivityModel
    let merged: MergedModel
    let workflow: WorkflowModel
    let settings = SettingsModel()
    let window = WindowModel()

    init() {
        AutoGitFeature.settings = settings
        Notifier.start()
        activity = ActivityModel(store: store)
        dryRun = DryRunModel(store: store, activity: activity)
        prs = PRsModel(store: store)
        merged = MergedModel(store: store)
        workflow = WorkflowModel(store: store)
        do {
            lastPass = try store.get().lastLivePassStart()
        } catch {
            summaryError = error.localizedDescription
        }
        refreshSummary()
        workflow.sendEvents = { [weak self] in self?.sendEvents() }
        // The failed notices of Last Call show from launch.
        workflow.reload()
        Task { while true { await tick(); try? await Task.sleep(for: .seconds(30)) } }
        // After sleep the 30 s tick may be late; check at once whether a pass or a refresh is overdue.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    /// The state and the last pass, for each place that shows them (`AutoGitStateLine`; ATT-3, WIN-2, D53).
    var statusLine: StatusLine {
        StatusLine(isOn: isOn, passRunning: passRunning, due: Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes), now: now,
                   problem: prs.github?.statusWarning, recordError: summaryError, last: summary)
    }

    /// Start from Stopped asks first (JOB-1, D53): a pass approves and merges real PRs, so the alert says what the first
    /// pass does with the current settings. Dry Run First shows the same pass with no writes, and the state stays Stopped.
    /// `opened` runs after the Pull Requests window opened.
    func askToStart(_ openWindow: OpenWindowAction, opened: () -> Void = {}) {
        while true {
            let (config, error) = loadConfig()
            let text = error.map { "\($0)\n\nNo pass runs until House Rules can read its settings." } ?? StartPlan.text(config)
            switch confirm("Start House Rules?", text, button: "Start", second: "Dry Run First") {
            case .action:
                if loadConfig() != (config, error) { continue }
                start()
            case .second:
                runDryRun(openWindow)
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
    }

    /// The Dry Run command: runs one dry run and opens Activity, where it is the first section (D55).
    func runDryRun(_ openWindow: OpenWindowAction) {
        dryRun.run()
        show(.activity, openWindow)
    }

    /// Opens the Pull Requests window on a page. The status row of the session window and the View menu come here.
    func show(_ page: Page, _ openWindow: OpenWindowAction) {
        window.page = page
        // Demo windows open behind the user's work, so a screenshot check never takes keystrokes.
        if !Demo.isOn { NSApp.activate(ignoringOtherApps: true) }
        openWindow(id: WindowModel.id)
    }

    func runNow() {
        Task { await pass(.runNow) }
    }

    private func tick() async {
        // Turned off in Rounds Settings: no pass and no fetch until it is on again.
        guard AutoGitFeature.isEnabled else { return }
        now = Date()
        intervalMinutes = loadConfig().0.intervalMinutes
        if isOn && now >= Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes) { await pass(.schedule) }
        // The auto refresh (PRS-3).
        await prs.refresh(olderThan: 300)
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
        // The same error as the pass before (offline, after a wake) is not news again.
        Notifier.post(Notice.summary(before: change.before, after: change.after, done: change.done,
                                     error: error == lastPassError ? nil : error))
        lastPassError = error
        refreshSummary()
        // Once a pass, not once an action: a reload reads up to 100 passes on the main thread.
        activity.reloadIfShown()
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
            let text = f.error ?? f.state?.statusWarning ?? "unknown error"
            log(started, "error \(text)")
            return text
        }
        // The user can turn House Rules off during the fetch: the pass stops here. `GitHub.write` refuses each later write.
        guard AutoGitFeature.isEnabled else { return AutoGitFeature.turnedOff }
        guard let asked = config.approve.reviewer.isEmpty ? [] : store.write({ try $0.askedReviews() }) else { return "Cannot read the record" }
        // Each action goes to the record as soon as it is done, so a crash or quit mid-pass loses none. A failed record
        // write (alerted) stops the pass.
        let stopped = await Pass.perform(Pass.plan(snap, config: config, asked: asked), reviewBody: config.approve.reviewBody,
                                         write: { await GitHub.write(gh, $0) }) { action, writeError in
            var err = writeError
            if case .review(let pr, let reviewer, let reasons) = action {
                if AutoGitFeature.isEnabled {
                    // Before the action row: a crash between the two loses a row and never asks twice.
                    let notice = Events.review(pr, reviewer: reviewer, reasons: reasons, config: config, at: Date())
                    guard store.write({ try $0.apply(notice, at: Date()) }) != nil else { return false }
                } else {
                    err = AutoGitFeature.turnedOff
                }
            }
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
            if case .merge(let pr, _) = action, err != AutoGitFeature.turnedOff {
                queueEvents(Events.changes(prs: [], merges: [(pr, err)], config: config, at: Date()))
            }
            return true
        }
        // A PR that merged had no block, so it gets no blocked event here.
        queueEvents(Events.changes(prs: snap.prs, merges: [], config: config, at: Date()))
        store.write { try $0.clearBlockedEvents(open: snap.prs) }
        let wanted = Events.reviewIDs(Pass.plan(snap, config: config)).union(inFlight.map { [$0] } ?? [])
        store.write { try $0.dropReviews(except: wanted) }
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
            showAlert(failure, err)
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

    /// Sends the pending event notices in a task of its own, so the caller does not wait for the command.
    private func sendEvents() {
        if sending { sendAgain = true; return }
        sending = true
        Task {
            repeat {
                sendAgain = false
                await sendPendingEvents()
            } while sendAgain
            sending = false
            workflow.reload()
        }
    }

    /// One sweep of the pending notices. Never in Demo mode, with House Rules off, or with no command. With Orca's
    /// program as the command and Orca not running, every notice waits and uses no try (EVT-7).
    private func sendPendingEvents() async {
        let command = loadConfig().0.events.command
        guard !Demo.isOn, AutoGitFeature.isEnabled else { return }
        guard !command.isEmpty else { return logWaitingReviews("the event command is empty") }
        if Orca.isOrca(command) {
            let orca = await Orca.state(program: command[0], env: GitHub.environment)
            workflow.orca = orca
            guard orca == .running else { return logWaitingReviews(orca == .notInstalled ? "Orca is not found" : "Orca is not running") }
        }
        waitingLine = nil
        guard let pending = store.write({ try $0.pendingEvents() }) else { return }
        for e in pending {
            var p = e.payload
            // The route at send time: a new bot, or a route turned off, applies to the notices not sent yet.
            guard loadConfig().0.recipient(of: p) != nil else { continue }
            if p.kind == .merged, p.mergeCommitSHA == nil, let gh = GitHub.ghPath() {
                p.mergeCommitSHA = (try? await GitHub.read(gh, Events.mergeCommitArguments(p))).flatMap(Events.mergeCommit)
            }
            // The awaits above let a pass, a merge, the switch or the settings change what is to send.
            let config = loadConfig().0, events = config.events
            guard AutoGitFeature.isEnabled, !events.command.isEmpty else { return }
            guard let recipient = config.recipient(of: p) else { continue }
            p.recipient = recipient
            guard store.write({ try $0.pendingEvents() })?.contains(e) == true else { continue }
            let at = Date()
            inFlight = e.id
            defer { inFlight = nil }
            if let err = await Events.send(p, command: events.command, env: GitHub.environment) {
                let tries = store.write { try $0.eventFailed(e, payload: p, error: err, at: at) } ?? 0
                log(at, "error event \(p.kind.rawValue) \(p.url): \(err)"
                    + (tries >= Events.maxTries ? "; no more tries after \(Events.maxTries)" : ""))
            } else {
                store.write { try $0.eventSent(e, payload: p, at: at) }
                log(at, "event \(p.kind.rawValue) \(p.url) to \(p.recipient)")
            }
        }
    }

    /// Reviews stand for approvals, so a sweep that cannot send them says so in the log.
    private func logWaitingReviews(_ why: String) {
        let config = loadConfig().0
        guard !config.approve.reviewer.isEmpty, let pending = store.write({ try $0.pendingEvents() }) else { return }
        let count = pending.count { $0.payload.kind == .review && config.recipient(of: $0.payload) != nil }
        let line = count == 0 ? nil : "\(count) review \(count == 1 ? "notice waits" : "notices wait"): \(why)"
        if let line, line != waitingLine { log(Date(), line) }
        waitingLine = line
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

/// The scene of House Rules in Rounds: the Pull Requests window (D54: "House Rules" names the feature, not a window).
/// House Rules has no menu bar item: the pull requests that need the user and its commands are in the session window of
/// Rounds (`AutoGitAttention`, D51).
public struct AutoGitScenes: Scene {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    public init() {}

    private var on: Bool { Demo.isOn ? Demo.showsAutoGit : stored }

    public var body: some Scene {
        // The lists are in one window with a sidebar (D15). The settings are pages of Rounds Settings (D50).
        Window("Pull Requests", id: WindowModel.id) {
            // One container for both states, so the window counts as open (a Dock icon, Command-Tab) in each of them.
            ZStack {
                if on {
                    MainView(model: AutoGitModel.shared, window: AutoGitModel.shared.window)
                } else {
                    ContentUnavailableView("House Rules Is Off", systemImage: "seal", description: Text("Turn it on in Rounds Settings, on the \(AutoGitSettingsPage.autoGit.title) page."))
                }
            }
            .onAppear { AppWindows.opened(WindowModel.id) }
            .onDisappear { AppWindows.closed(WindowModel.id) }
        }
        .defaultSize(width: 880, height: 560)
        // Rounds opens no window at launch.
        .defaultLaunchBehavior(.suppressed)
        .commands { AppCommands() }
    }
}

/// The View menu's pages: each opens the Pull Requests window on its page.
struct AppCommands: Commands {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            if Demo.isOn ? Demo.showsAutoGit : stored {
                ForEach(Page.allCases) { page in
                    Button(page.title) { AutoGitModel.shared.show(page, openWindow) }.keyboardShortcut(page.key.map { KeyboardShortcut($0) })
                }
                Divider()
            }
        }
    }
}
