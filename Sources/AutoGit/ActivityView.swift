import AutoGitCore
import Observation
import SwiftUI

/// Activity: the passes in the record and their actions, newest first. It replaces the text log for people.
@MainActor @Observable
final class ActivityModel {
    enum Scope: String { case live, dryRuns }

    /// The passes that show; a change loads them again.
    var scope = Scope.live { didSet { if scope != oldValue { load() } } }
    private(set) var sections: [PRSection] = []
    private(set) var passCount = 0
    private(set) var error: String?
    /// The dry run that the first section of the page shows (`DryRunModel.section`). The Dry Runs scope leaves it out,
    /// so one dry run shows one time (D55).
    @ObservationIgnored var shownDryRun: Int64?
    /// The page shows, so a new action loads the passes again.
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private let store: SharedStore
    static let limit = 100

    init(store: SharedStore) {
        self.store = store
    }

    func open() {
        isShown = true
        load()
    }

    func close() {
        isShown = false
    }

    func reloadIfShown() {
        if isShown { load() }
    }

    private func load() {
        do {
            let s = try store.get()
            let passes = try s.passes(limit: Self.limit, dryRun: scope == .dryRuns).filter { $0.id != shownDryRun }
            let records = try passes.map { (pass: $0, actions: try s.actions(passID: $0.id)) }
            sections = PRList.activity(passes: records, when: { Self.when.string(from: $0) },
                                       time: { $0.formatted(date: .omitted, time: .shortened) })
            passCount = passes.count
            error = nil
        } catch {
            self.error = "Cannot read the record: \(error.localizedDescription)"
        }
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

/// Activity (D15): one section a pass, with its time, trigger and counts; skips fold, and passes in a row that only
/// skipped share one folded section (D23). The dry run of this launch, in progress and then its result, is the first
/// section, above the passes of each scope (D55). Scope: Live, or Dry Runs (the earlier dry runs in the record).
struct ActivityPage: View {
    @Bindable var model: ActivityModel
    let dryRun: DryRunModel
    let list: PRListState
    /// Opens a page of Rounds Settings by its name ("auto-approve"), which the note of a rule that is off links to.
    let openPage: (String) -> Void

    var body: some View {
        PRListView(title: "Activity", subtitle: subtitle, sections: Self.sections(model, dryRun), state: list, openNote: openPage) {
            ContentUnavailableView(model.scope == .live ? "No Passes" : "No Dry Runs", systemImage: Page.activity.symbol,
                                   description: Text(model.scope == .live ? "Start or Run Now runs a pass." : "Dry Run runs one."))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = model.error { ErrorLine(text: error) }
        }
        // The scope is in the toolbar (LST-1); in the content, rows scrolled under it.
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Passes", selection: $model.scope) {
                    Text("Live").tag(ActivityModel.Scope.live)
                    Text("Dry Runs").tag(ActivityModel.Scope.dryRuns)
                }
                .pickerStyle(.segmented)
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
        .onAppear { model.open() }
        .onDisappear { model.close() }
    }

    /// The sections of the page: the dry run of this launch, then the passes of the scope.
    static func sections(_ model: ActivityModel, _ dryRun: DryRunModel) -> [PRSection] {
        (dryRun.section.map { [$0] } ?? []) + model.sections
    }

    private var subtitle: String {
        switch model.passCount {
        case 0: ""
        case 1: "1 pass"
        case ActivityModel.limit: "Last \(ActivityModel.limit) passes"
        default: "\(model.passCount) passes"
        }
    }
}
