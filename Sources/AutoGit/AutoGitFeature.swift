import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

// Command Line Tools have no SwiftUI macro plugin: no @State, @Entry or #Preview (ADR 0001).
// View state lives in @Observable models that the app owns; views bind them with @Bindable.

/// The Auto Git pages of Rounds Settings (spec 5.4, 8). The raw value is the page's name in a `--demo-scene`
/// (`settings-auto-git`). Auto Git owns their names and their forms; Rounds puts them in its Settings sidebar.
public enum AutoGitSettingsPage: String, CaseIterable, Sendable {
    case autoGit = "auto-git", autoApprove = "auto-approve", autoMerge = "auto-merge"

    public var title: String {
        switch self {
        case .autoGit: "Auto Git"
        case .autoApprove: "Auto Approve"
        case .autoMerge: "Auto Merge"
        }
    }

    public var symbol: String {
        switch self {
        case .autoGit: "checkmark.seal"
        case .autoApprove: "checkmark.circle"
        case .autoMerge: "arrow.triangle.merge"
        }
    }

    public var summary: String {
        switch self {
        case .autoGit: "Approves and merges GitHub pull requests on a timer."
        case .autoApprove: "Approves your teammates' PRs that pass the rules."
        case .autoMerge: "Merges your own PRs when every condition holds."
        }
    }
}

/// Auto Git as a part of Rounds: the calls that Rounds makes. Auto Git is off until the user turns it on in Rounds
/// Settings; while it is off, it shows nothing, runs no `gh` and makes no model.
public enum AutoGitFeature {
    /// The user default of the setting "Auto Git".
    public static let enabledKey = "autoGitEnabled"

    /// The settings that Quit saves; set when the app model starts.
    @MainActor static weak var settings: SettingsModel?

    /// Demo mode reads no setting: Auto Git is on only when the demo asks for one of its scenes.
    public static var isEnabled: Bool { Demo.isOn ? Demo.showsAutoGit : UserDefaults.standard.bool(forKey: enabledKey) }

    /// `Rounds --auto-git-dry-run`: prints one dry pass and exits. Call it before the app starts.
    public static func runCommandLine() { CLI.runIfAsked() }

    /// After launch: makes the model, so that passes run with no window open, and opens the demo scene.
    @MainActor public static func start() {
        guard isEnabled else { return }
        Demo.start(AutoGitModel.shared)
    }

    /// Quit does not end the editing of a text field, so a typed value that is valid saves here (SET-6).
    @MainActor public static func willTerminate() { settings?.commitDrafts() }

    /// Rounds sets it: selects a page of Rounds Settings. The caller then opens the Settings window.
    @MainActor public static var selectSettingsPage: @MainActor (AutoGitSettingsPage) -> Void = { _ in }

    /// The text of an action or a pass that stopped because the user turned Auto Git off.
    static let turnedOff = "Auto Git was turned off"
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
            alertLater("Record Was Damaged", "Auto Git moved the damaged record to \(moved.path) and started a new one.")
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
    /// Made at first use, which is only while Auto Git is on.
    static let shared = AutoGitModel()

    /// On: passes run every interval. Kept across launches; demo mode neither reads nor saves it.
    private(set) var isOn = Demo.isOn ? false : UserDefaults.standard.bool(forKey: AutoGitModel.onKey)
    /// The start of the last live pass; the next pass is due one interval after it.
    private(set) var lastPass: Date?
    private(set) var passRunning = false
    private(set) var summary: PassSummary?
    /// Set when the record cannot be read; the menu shows it in place of the summary.
    private(set) var summaryError: String?
    var intervalMinutes = 10
    var now = Date()
    @ObservationIgnored private let store = SharedStore()
    /// The error of the last live pass, so the same failure posts one notice (NTF-1).
    @ObservationIgnored private var lastPassError: String?
    /// True after a log write failed, so its alert shows once and not once a line, until a write works again.
    @ObservationIgnored private var logFailed = false
    let dryRun: DryRunModel
    let prs: PRsModel
    let activity: ActivityModel
    let merged: MergedModel
    let settings = SettingsModel()
    let window = WindowModel()

    init() {
        AutoGitFeature.settings = settings
        Notifier.start()
        activity = ActivityModel(store: store)
        dryRun = DryRunModel(store: store, activity: activity)
        prs = PRsModel(store: store)
        merged = MergedModel(store: store)
        do {
            lastPass = try store.get().lastLivePassStart()
        } catch {
            summaryError = error.localizedDescription
        }
        refreshSummary()
        Task { while true { await tick(); try? await Task.sleep(for: .seconds(30)) } }
        // After sleep the 30 s tick may be late; check at once whether a pass or a refresh is overdue.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    var symbol: String {
        if prs.github?.blocksJob == true { return "exclamationmark.triangle" }
        return isOn ? "checkmark.seal.fill" : "seal"
    }

    /// The open PR count next to the icon, when the setting is on and the count is known (MNU-2).
    var menuBarCount: Int? { settings.showPRCount ? prs.openCount : nil }

    /// The PRs that need the user, while the count shows: more than 0 puts an orange dot on the icon (MNU-2, D32).
    var menuBarNeedsYou: Int { menuBarCount == nil ? 0 : prs.needsYouCount ?? 0 }

    var statusText: String {
        MenuStatus.state(isOn: isOn, passRunning: passRunning, due: Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes), now: now)
    }

    /// The status item of the menu (MNU-1, D42).
    var menuStatus: MenuStatus {
        MenuStatus(isOn: isOn, passRunning: passRunning, due: Pass.nextDue(last: lastPass, intervalMinutes: intervalMinutes), now: now,
                   problem: prs.github?.menuWarning, recordError: summaryError, last: summary)
    }

    func start() {
        isOn = true
        if !Demo.isOn { UserDefaults.standard.set(true, forKey: Self.onKey) }
        runNow()
    }

    func stop() {
        isOn = false
        if !Demo.isOn { UserDefaults.standard.set(false, forKey: Self.onKey) }
    }

    /// Opens the Auto Git window on a page. The menu, the app menu and the View menu all come here.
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
            let text = f.error ?? f.state?.menuWarning ?? "unknown error"
            log(started, "error \(text)")
            return text
        }
        // The user can turn Auto Git off during the fetch: the pass stops here. `GitHub.write` refuses each later write.
        guard AutoGitFeature.isEnabled else { return AutoGitFeature.turnedOff }
        // Each action goes to the record as soon as it is done, so a crash or quit mid-pass loses none. A failed record
        // write (alerted) stops the pass.
        return await Pass.perform(Pass.plan(snap, config: config), reviewBody: config.approve.reviewBody,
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
            return true
        }
    }

    /// A merge or close that the user asked for in My PRs (PRS-8). It runs as its own pass with trigger `manual`, so it
    /// is in the record, the log and Activity like a pass's actions, but it does not move the schedule (JOB-4).
    func manual(_ action: Pass.Action) async {
        let (pr, args, failure, progress): (PullRequest, [String], String, String)
        switch action {
        case .merge(let p, let a): (pr, args, failure, progress) = (p, a, "Could Not Merge the PR", "Merging…")
        case .close(let p): (pr, args, failure, progress) = (p, Pass.closeArguments(p), "Could Not Close the PR", "Closing…")
        case .approve, .skip: return
        }
        guard let gh = GitHub.ghPath() else {
            showAlert(failure, "gh is not installed.")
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

/// Auto Git's scenes in Rounds: the menu bar item and the Auto Git window. The menu bar item shows only while Auto Git
/// is on; the user can also drag it out of the menu bar, which turns Auto Git off.
public struct AutoGitScenes: Scene {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    public init() {}

    private var on: Bool { Demo.isOn ? Demo.showsAutoGit : stored }

    public var body: some Scene {
        MenuBarExtra(isInserted: Binding(get: { on }, set: { if !Demo.isOn { stored = $0 } })) {
            if on { MenuContent(model: AutoGitModel.shared) }
        } label: {
            if on { MenuLabel(model: AutoGitModel.shared) }
        }
        // The lists are in one window with a sidebar (D15). The settings are pages of Rounds Settings (D50).
        Window("Auto Git", id: WindowModel.id) {
            // One container for both states, so the window counts as open (a Dock icon, Command-Tab) in each of them.
            ZStack {
                if on {
                    MainView(model: AutoGitModel.shared, window: AutoGitModel.shared.window)
                } else {
                    ContentUnavailableView("Auto Git Is Off", systemImage: "seal", description: Text("Turn it on in Rounds Settings, on the Auto Git page."))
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

/// The status item shows the image, then the text (MNU-2).
struct MenuLabel: View {
    let model: AutoGitModel

    var body: some View {
        HStack {
            if model.menuBarNeedsYou > 0 { Image(nsImage: Self.dotted(model.symbol)) } else { Image(systemName: model.symbol) }
            if let count = model.menuBarCount { Text("\(count)").monospacedDigit() }
        }
        .accessibilityLabel("Auto Git: \(model.statusText)" + (model.menuBarCount.map { ", \($0) open PRs" } ?? "")
            + (model.menuBarNeedsYou > 0 ? ", \(model.menuBarNeedsYou) need you" : ""))
    }

    /// The icon with a small orange dot at its top right (MNU-2). A status item draws a template image in one colour, so
    /// this image is not a template: it draws the symbol in the label colour of the menu bar's appearance at draw time.
    private static func dotted(_ symbol: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return NSImage()
        }
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
            // A clear ring keeps the dot apart from the symbol.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// The View menu's pages: each opens the Auto Git window on its page.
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

/// The quick switch: the status item, then the commands. Only state has colour: the status dot and the PR marks
/// (DESIGN.md P4, D42); the account, Activity and Check for Updates are in the window.
struct MenuContent: View {
    @Bindable var model: AutoGitModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // A click opens Activity, where the last pass is in full.
        let status = model.menuStatus
        Button { model.show(.activity, openWindow) } label: {
            Image(nsImage: Self.mark(status.dot, size: 8))
            Text(status.title)
            Text(status.detail)
        }
        .accessibilityLabel("\(status.title). \(status.detail)")
        Divider()
        if model.isOn {
            item("Stop", "stop.fill") { model.stop() }
        } else {
            item("Start", "play.fill", disabled: ghBlocks) { model.start() }
        }
        item("Run Now", "bolt.fill", disabled: !model.isOn || model.passRunning || ghBlocks) { model.runNow() }
        item("Dry Run", "eye", disabled: model.dryRun.running) {
            model.dryRun.run()
            model.show(.dryRun, openWindow)
        }
        Divider()
        if model.settings.showPRsInMenu, model.prs.openCount != nil {
            openPRs
        } else {
            item("My PRs: \(model.prs.menuText)", Page.myPRs.symbol) { model.show(.myPRs, openWindow) }
                .keyboardShortcut("1")
        }
        // Rounds Settings on the Auto Git page: one Settings window for the whole app (D50).
        item("Settings…", "gearshape") {
            AutoGitFeature.selectSettingsPage(.autoGit)
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        item("Quit Rounds", "power") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    /// The open PRs as items (MNU-3): the CI mark, the title, and under it the repo, number and first reason. A click
    /// opens the PR on GitHub.
    @ViewBuilder private var openPRs: some View {
        let menu = PRList.menu(PRList.myPRs(model.prs.prs, config: model.prs.config))
        ForEach(menu.sections) { s in
            Section(s.title) {
                ForEach(s.rows) { r in
                    Button {
                        if let url = r.url { NSWorkspace.shared.open(url) }
                    } label: {
                        Image(nsImage: Self.mark(r.mark))
                        Text(Self.cut(r.title))
                        Text(r.subtitle.components(separatedBy: " · ").first ?? "")
                    }
                    .badge(r.reasons.first.map { Text($0.text) })
                    .accessibilityLabel("\(r.mark.name), \(r.title)")
                }
            }
        }
        Divider()
        if menu.hidden > 0 {
            item("Show All \(model.prs.prs.count) in My PRs", Page.myPRs.symbol) { model.show(.myPRs, openWindow) }
                .keyboardShortcut("1")
        } else {
            // The page that was open last.
            item("Open Auto Git", "macwindow") { model.show(model.window.page ?? .myPRs, openWindow) }
                .keyboardShortcut("1")
        }
    }

    /// A row mark in its colour: a menu draws its images as templates (one colour) unless the image says otherwise.
    private static func mark(_ m: RowMark, size: CGFloat = 11) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: m.tone.nsColor))
        let image = NSImage(systemSymbolName: m.symbol, accessibilityDescription: m.name)?.withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = false
        return image
    }

    /// A menu does not cut a long title, so the menu would grow to its width.
    private static func cut(_ s: String) -> String { s.count > 50 ? s.prefix(49) + "…" : s }

    private func item(_ title: String, _ symbol: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }.disabled(disabled)
    }

    /// No gh or no gh login: a pass would fail, so it does not start.
    private var ghBlocks: Bool { model.prs.github?.blocksJob ?? false }
}
