import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// When the user last looked at Activity: what came after is new (ACT-1). A return within 10 minutes is the same visit.
struct ActivityVisit {
    static let key = "activityLastVisit"
    /// Nil in demo mode: nothing is read or saved.
    let defaults: UserDefaults?
    /// The last good load of the visit before this one. Nil: no visit on record, so nothing shows as new.
    private(set) var since: Date?
    private var left: Date?
    /// The time of the last good load, which is what the user saw.
    private var seen: Date?

    init(defaults: UserDefaults?, since: Date? = nil) {
        self.defaults = defaults
        self.since = since
    }

    mutating func open(at now: Date) {
        if let left, now.timeIntervalSince(left) < 600 { return }
        if let defaults { since = defaults.object(forKey: Self.key) as? Date }
    }

    mutating func loaded(at time: Date) { seen = time }

    mutating func close(at now: Date) {
        left = now
        if let seen { defaults?.set(seen, forKey: Self.key) }
    }
}

/// The reads of Activity, off the main thread: they build a week of passes, and the search reads each skip of it.
actor ActivityReader {
    struct Page: Sendable {
        let sections: [PRSection]
        /// The rows of the passes that are open, by pass.
        let passes: [Int64: [PRRow]]
    }

    private let path: URL
    private var opened: ActionStore?

    init(path: URL) { self.path = path }

    /// A connection of its own. The shared store made the file.
    private func store() throws -> ActionStore {
        try Task.checkCancellation()
        if let opened { return opened }
        let store = try ActionStore(existing: path)
        opened = store
        return store
    }

    func page(dryRun: Bool, hiding: Int64?, visit: Date?, retries: Set<ActionRecord.Kind>, open: [Int64], now: Date) throws -> Page {
        let store = try store(), calendar = Calendar.current
        let snapshot = try store.activity(since: ActivityFeed.start(now: now, calendar: calendar), dryRun: dryRun, hiding: hiding)
        return Page(sections: ActivityFeed.sections(snapshot, now: now, calendar: calendar, visit: visit, retries: retries),
                    passes: Dictionary(uniqueKeysWithValues: try open.map { ($0, try rows(passID: $0, dryRun: dryRun)) }))
    }

    func rows(passID: Int64, dryRun: Bool) throws -> [PRRow] {
        let store = try store()
        return ActivityFeed.rows(try store.actions(passID: passID), dryRun: dryRun, reviews: try store.eventNotices())
    }

    func earlier(matching text: String, dryRun: Bool, now: Date) throws -> [PRRow] {
        let calendar = Calendar.current
        let skips = try store().skips(matching: text, since: ActivityFeed.start(now: now, calendar: calendar), dryRun: dryRun)
        return ActivityFeed.earlier(skips, now: now, calendar: calendar)
    }

    func history(_ url: URL) throws -> [PRHistoryEntry] {
        let pr = pullRef(url)
        guard let repo = pr.repo, let number = pr.number else { return [] }
        return try store().history(repo: repo, number: number)
    }
}

/// The state of the Activity page (D75).
@MainActor @Observable
final class ActivityModel {
    enum Scope: String { case live, dryRuns }

    struct Opened {
        var rows: [PRRow] = []
        var problem: String?
    }

    struct History {
        let url: URL
        var entries: [PRHistoryEntry] = []
        var problem: String?
    }

    /// The passes that show; a change loads them again.
    var scope = Scope.live {
        didSet {
            guard scope != oldValue else { return }
            (sections, earlier, updated) = ([], [], nil)
            load()
        }
    }
    private(set) var sections: [PRSection] = []
    /// The last good load of the scope; nil before the first one.
    private(set) var updated: Date?
    var error: String? { loadError ?? searchError }
    private var loadError: String?
    private var searchError: String?
    /// The passes that the user opened, by scope: their lines stay open while the other scope shows.
    private var passes: [Scope: [Int64: Opened]] = [:]
    /// The answer of the record to the search.
    private var earlier: [PRRow] = []
    /// The history of the row whose details show.
    private(set) var history: History?
    /// The dry run that the first section of the page shows (`DryRunModel.section`). The Dry Runs scope leaves it out,
    /// so one dry run shows one time (D55).
    @ObservationIgnored var shownDryRun: Int64?
    /// The failed actions that a later pass tries again (`AutoGitModel.retries`).
    @ObservationIgnored var retries: () -> Set<ActionRecord.Kind> = { [] }
    /// The page shows, so a new action loads the passes again.
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var visit: ActivityVisit
    @ObservationIgnored private var query = ""
    @ObservationIgnored private(set) var loading: Task<Void, Never>?
    @ObservationIgnored private(set) var searching: Task<Void, Never>?
    @ObservationIgnored private let store: SharedStore
    @ObservationIgnored private let reader: ActivityReader
    @ObservationIgnored private let now: () -> Date

    init(store: SharedStore, visit: ActivityVisit = Demo.isOn ? Demo.visit : ActivityVisit(defaults: .standard), now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.visit = visit
        self.now = now
        reader = ActivityReader(path: store.path)
        // Today is another day, and one more day is out of the 7.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadIfShown() }
        }
    }

    func open() {
        isShown = true
        visit.open(at: now())
        load()
    }

    /// The page left the screen, its window closed, or the app quits.
    func close() {
        guard isShown else { return }
        isShown = false
        loading?.cancel()
        visit.close(at: now())
    }

    func reloadIfShown() {
        if isShown { load() }
    }

    /// The newest load wins: it cancels the one before.
    private func load() {
        loading?.cancel()
        let at = now(), dryRun = scope == .dryRuns, retries = retries()
        loading = Task {
            do {
                let page = try await read { [shownDryRun, since = dryRun ? nil : visit.since, open = Array(passes[scope, default: [:]].keys)] in
                    try await $0.page(dryRun: dryRun, hiding: shownDryRun, visit: since, retries: retries, open: open, now: at)
                }
                guard !Task.isCancelled else { return }
                (sections, updated, loadError) = (page.sections, at, nil)
                passes[scope, default: [:]].merge(page.passes.mapValues { Opened(rows: $0) }) { $1 }
                if !dryRun { visit.loaded(at: at) }
            } catch {
                if !Task.isCancelled { loadError = Self.text(error) }
            }
        }
        search(query)
    }

    /// The shared store opens first: it makes the file, or moves a damaged one aside.
    private func read<T: Sendable>(_ body: @Sendable (ActivityReader) async throws -> T) async throws -> T {
        _ = try store.get()
        return try await body(reader)
    }

    private static func text(_ error: any Error) -> String { "Cannot read the record: \(error.localizedDescription)" }

    /// The rows of a pass load when the user opens its line.
    @discardableResult
    func open(_ line: PRSection.Fold) -> Task<Void, Never>? {
        guard let id = line.passID else { return nil }
        let scope = scope
        return Task {
            do {
                passes[scope, default: [:]][id] = Opened(rows: try await read { try await $0.rows(passID: id, dryRun: scope == .dryRuns) })
            } catch {
                passes[scope, default: [:]][id] = Opened(problem: Self.text(error))
            }
        }
    }

    /// Asks the record for the PRs that earlier passes skipped. An answer to an older text is dropped.
    func search(_ text: String) {
        searching?.cancel()
        query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            (earlier, searchError) = ([], nil)
            return
        }
        let at = now(), dryRun = scope == .dryRuns
        searching = Task { [query] in
            do {
                let rows = try await read { try await $0.earlier(matching: query, dryRun: dryRun, now: at) }
                if !Task.isCancelled { (earlier, searchError) = (rows, nil) }
            } catch {
                if !Task.isCancelled { searchError = Self.text(error) }
            }
        }
    }

    func loadHistory(_ url: URL) async {
        do {
            let entries = try await read { try await $0.history(url) }
            if !Task.isCancelled { history = History(url: url, entries: entries) }
        } catch {
            if !Task.isCancelled { history = History(url: url, problem: Self.text(error)) }
        }
    }

    /// The sections as the page shows them: with the matches of a search, and with the rows of the open passes.
    func shown(_ sections: [PRSection], _ query: String) -> [PRSection] {
        let found = query.trimmingCharacters(in: .whitespaces).isEmpty ? sections
            : ActivityFeed.search(sections, query, earlier: earlier, dryRun: scope == .dryRuns)
        return found.map { section in
            var section = section
            section.folds = section.folds.map(filled)
            return section
        }
    }

    private func filled(_ line: PRSection.Fold) -> PRSection.Fold {
        var line = line
        if let pass = line.passID.flatMap({ passes[scope]?[$0] }) { (line.rows, line.problem) = (pass.rows, pass.problem) }
        line.folds = line.folds.map(filled)
        return line
    }

    /// "Today at 14:02", "Yesterday at 18:20", "5 Dec 2026 at 09:10", in the user's locale.
    static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
}

/// Activity by day (ACT-1). The dry run of this launch is the first section of each scope, above the days (D55).
struct ActivityPage: View {
    @Bindable var model: ActivityModel
    let dryRun: DryRunModel
    let workflow: WorkflowModel
    let list: PRListState
    /// Opens a settings page by its name ("auto-approve"), for the link in a fold line.
    let openPage: (String) -> Void

    var body: some View {
        PRListView(title: "Activity", subtitle: Self.subtitle(model.scope, hasDryRun: dryRun.section != nil), sections: Self.sections(model, dryRun), state: list,
                   search: model.shown, commands: commands, openNote: openPage, opened: { model.open($0) },
                   details: { AnyView(ActivityDetailsView(row: $0, model: model)) }) {
            // Before the first answer the page says nothing, not that it is empty.
            if model.updated != nil {
                ContentUnavailableView(model.scope == .live ? "No Passes" : "No Dry Runs", systemImage: Page.activity.symbol,
                                       description: Text(model.scope == .live ? "Start or Run Now runs a pass." : "Dry Run runs one."))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = model.error { ErrorLine(text: error) }
        }
        // The scope is in the toolbar (LST-1); in the content, rows scrolled under it.
        .toolbar {
            // With no window title, the buttons would go to the left.
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Picker("Passes", selection: $model.scope) {
                    Text("Live").tag(ActivityModel.Scope.live)
                    Text("Dry Runs").tag(ActivityModel.Scope.dryRuns)
                }
                // A menu, so it does not look like a second set of tabs.
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("Show live passes or earlier dry runs")
            }
            ToolbarItem(placement: .primaryAction) {
                // An icon, as Refresh is on My PRs and Merged: the words "Dry Run" beside the scope "Dry Runs" read as one control.
                Button("Dry Run", systemImage: "eye") { dryRun.run() }
                    .keyboardShortcut("r")
                    .disabled(dryRun.running)
                    .help("Show what a pass would do, with no writes to GitHub (⌘R)")
            }
        }
        .onChange(of: list.query) { _, text in model.search(text) }
        .onAppear { model.open() }
        .onDisappear { model.close() }
    }

    /// The page says which runs it shows also when the menu of the toolbar is in the overflow menu.
    /// - Parameter hasDryRun: the dry run of this launch is the first section, also over the live passes.
    static func subtitle(_ scope: ActivityModel.Scope, hasDryRun: Bool) -> String {
        scope == .live ? hasDryRun ? "The last dry run, then the live passes of the last 7 days" : "Live passes of the last 7 days" : "Dry runs of the last 7 days. They changed nothing on GitHub."
    }

    static func sections(_ model: ActivityModel, _ dryRun: DryRunModel) -> [PRSection] {
        (dryRun.section.map { [$0] } ?? []) + model.sections
    }

    /// Send Again on a review that has no try left (EVT-7): the id of its row is the id of its notice.
    func commands(_ row: PRRow) -> [RowCommand] {
        guard let notice = workflow.notices.first(where: { $0.id == row.id }) else { return [] }
        return [RowCommand(title: "Send Again", isButton: true) { workflow.sendAgain([notice]) }]
    }
}

/// The details of an open row (PRS-9): what the passes did with its PR, or the full error of a row with no PR.
struct ActivityDetailsView: View {
    let row: PRRow
    let model: ActivityModel

    var body: some View {
        content
            .font(.callout)
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lifted()
            .textSelection(.enabled)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Details of \(row.title)")
            // A new load of the page can have a new line of the history.
            .task(id: "\(row.url?.absoluteString ?? "") \(model.updated?.timeIntervalSince1970 ?? 0)") {
                if let url = row.url { await model.loadHistory(url) }
            }
    }

    @ViewBuilder private var content: some View {
        if let url = row.url {
            if let history = model.history, history.url == url {
                if let problem = history.problem {
                    Text(problem).foregroundStyle(RowMark.Tone.failed.textColor)
                } else if history.entries.isEmpty {
                    Text("No live pass in the record has this PR.").foregroundStyle(Color.quiet)
                } else {
                    entries(history.entries)
                }
            } else {
                Text("Reading the record").foregroundStyle(Color.quiet)
            }
        } else {
            Text(([row.status?.text] + row.notes).compactMap { $0 }.joined(separator: "\n"))
        }
    }

    /// One line for each change, not for each pass.
    private func entries(_ entries: [PRHistoryEntry]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.md, verticalSpacing: Space.xs) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                GridRow {
                    Text(Calendar.current.isDateInToday(e.at) ? e.at.formatted(date: .omitted, time: .shortened) : ActivityModel.when.string(from: e.at))
                        .monospacedDigit().foregroundStyle(Color.quiet).fixedSize().gridColumnAlignment(.trailing)
                    Text(e.status)
                    Text(e.passes == 1 ? e.trigger : "\(e.passes) passes").foregroundStyle(Color.quiet).fixedSize()
                }
            }
        }
    }
}
