import AutoGitCore
import Observation
import SwiftUI

/// A dry run: what the next live pass would do (JOB-3). Activity shows the last one of this launch as its first
/// section (DRY-1, D55), and its Dry Run button (Command-R) runs one.
@MainActor @Observable
final class DryRunModel {
    var running = false
    private var sections: [PRSection] = []
    /// Nil until the first dry run ends.
    private var finished: Date?
    /// The pass of the last dry run in the record. It names the section, so a new dry run shows unfolded.
    private var passID: Int64?
    @ObservationIgnored private let store: SharedStore
    @ObservationIgnored private let activity: ActivityModel

    init(store: SharedStore, activity: ActivityModel) {
        self.store = store
        self.activity = activity
    }

    /// The dry run as a section of Activity: in progress, then its result. Nil until the first dry run starts.
    var section: PRSection? {
        passID.map {
            PRList.dryRunSection(sections, id: $0, finished: running ? nil : finished.map(ActivityModel.when.string(from:)))
        }
    }

    /// One pass with no writes to GitHub; the record gets it as a dry-run pass. Rules that are off run too, so the
    /// result shows what they would do. An error that stops it shows as one red row.
    func run() {
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            let started = Date()
            guard let passID = store.write({ try $0.beginPass(source: .app, trigger: .dryRun, dryRun: true, at: started) }) else { return }
            sections = []
            self.passID = passID
            activity.shownDryRun = passID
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
            let plan = store.write { try $0.plan(snap, config: config, includeOff: true) }
                ?? Pass.plan(snap, config: config, includeOff: true)
            store.write { s in
                for action in plan { try s.insert(action.record(passID: passID, error: nil, at: Date(), dryRun: true)) }
            }
            sections = PRList.dryRun(plan, config: config, error: nil, at: started)
        }
    }
}
