import AutoGitCore
import Observation
import SwiftUI

@MainActor @Observable
final class DryRunModel {
    var running = false
    private(set) var sections: [PRSection] = []
    /// Nil until the first dry run ends.
    private(set) var finished: Date?
    @ObservationIgnored private let store: SharedStore
    @ObservationIgnored private let activity: ActivityModel

    init(store: SharedStore, activity: ActivityModel) {
        self.store = store
        self.activity = activity
    }

    /// One pass with no writes to GitHub; the record gets it as a dry-run pass. Functions that are off run too, so the
    /// result shows what they would do. An error that stops it shows as one row in Errors.
    func run() {
        guard !running else { return }
        running = true
        sections = []
        Task {
            defer { running = false }
            let started = Date()
            guard let passID = store.write({ try $0.beginPass(source: .app, trigger: .dryRun, dryRun: true, at: started) }) else { return }
            var error: String?
            defer {
                store.write { try $0.finishPass(passID, at: Date(), error: error) }
                finished = Date()
                activity.reloadIfShown()
            }
            let (config, configError) = loadConfig()
            if let configError {
                error = configError
                sections = PRList.dryRun([], config: config, error: configError, at: started)
                return
            }
            let f = await GitHub.fetch(config: config, withApprove: Pass.approveRuns(config.approve, includeOff: true))
            guard let snap = f.snapshot else {
                let text = f.error ?? f.state?.statusWarning ?? "Unknown error."
                error = text
                sections = PRList.dryRun([], config: config, error: text, at: started)
                return
            }
            let plan = Pass.plan(snap, config: config, includeOff: true)
            store.write { s in
                for action in plan { try s.insert(action.record(passID: passID, error: nil, at: Date(), dryRun: true)) }
            }
            sections = PRList.dryRun(plan, config: config, error: nil, at: started)
        }
    }
}

/// Dry Run: what the next live pass would do (JOB-3). Run Again (Command-R) checks again. The note of a function that
/// is off opens its Settings page (DRY-1).
struct DryRunPage: View {
    @Bindable var model: DryRunModel
    let list: PRListState
    /// Opens a page by its `--demo-scene` name, which `PRSection.noteTarget` uses.
    let openPage: (String) -> Void

    var body: some View {
        PRListView(title: "Dry Run", subtitle: subtitle, sections: model.sections, state: list, openNote: openPage) {
            if model.running {
                ProgressView("Checking PRs")
            } else if model.finished == nil {
                ContentUnavailableView("No Dry Run Yet", systemImage: "eye",
                                       description: Text("Run Again checks the PRs and writes nothing to GitHub."))
            } else {
                ContentUnavailableView("Nothing to Do", systemImage: "checkmark.circle", description: Text("No PR to approve or merge."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Run Again", systemImage: "arrow.clockwise") { model.run() }
                    .keyboardShortcut("r")
                    .disabled(model.running)
                    .help("Check the PRs again without writing to GitHub (⌘R)")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                Label("Nothing is approved or merged in a dry run. Functions that are off run too.", systemImage: "eye")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
    }

    private var subtitle: String {
        if model.running { return "Checking PRs" }
        return model.finished.map { "Finished \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
    }
}
