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
            let passes = try s.passes(limit: Self.limit, dryRun: scope == .dryRuns)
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
    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
}

/// Activity (D15): one section a pass, with its time, trigger and counts; skips fold, and passes in a row that only
/// skipped share one folded section (D23). Scope: Live or Dry Runs.
struct ActivityPage: View {
    @Bindable var model: ActivityModel
    let list: PRListState

    var body: some View {
        PRListView(title: "Activity", subtitle: subtitle, sections: model.sections, state: list) {
            ContentUnavailableView(model.scope == .live ? "No Passes" : "No Dry Runs", systemImage: "clock",
                                   description: Text(model.scope == .live ? "Start or Run Now runs a pass." : "Dry Run in the session window runs one."))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = model.error { ErrorLine(text: error) }
        }
        // The scope is the page's one toolbar control (LST-1); in the content, rows scrolled under it.
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Passes", selection: $model.scope) {
                    Text("Live").tag(ActivityModel.Scope.live)
                    Text("Dry Runs").tag(ActivityModel.Scope.dryRuns)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show live passes or dry runs")
            }
        }
        .onAppear { model.open() }
        .onDisappear { model.close() }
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
