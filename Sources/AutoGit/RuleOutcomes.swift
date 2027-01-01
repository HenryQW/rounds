import AutoGitCore
import RoundsUI

extension RuleStep.Part {
    static let waits = Self("hourglass", .waits, "Waits", phrase: "The next pass checks it again.")
    static let notLookedAt = Self("magnifyingglass", .skipped, "Not looked at", phrase: "The search on GitHub leaves the PR out, so Activity does not show it.")
    static let skipped = Self("forward.fill", .skipped, "Skipped", phrase: "House Rules does nothing with the PR in this pass. A dry run in Activity shows the reason.")
    static let noNotice = Self("forward.fill", .skipped, "No notice", phrase: "House Rules sends nothing.")
    static let notSent = Self("exclamationmark.triangle.fill", .failed, "Not sent", phrase: "House Rules does not try again. Last Call shows it, with Send Again.")

    static func outcome(_ tone: RowMark.Tone) -> Self {
        switch tone {
        case .failed: Self("exclamationmark.triangle.fill", .failed, "Failed", phrase: "A check failed, or the PR has a merge conflict. Each pass checks it again.")
        case .needsUser: Self("exclamationmark.circle.fill", .needsYou, "Needs you", phrase: "The PR cannot merge until you act. Each pass checks it again.")
        case .running, .ready, .muted, .merged, .waits: .waits
        }
    }
}

extension MergeBlock {
    static let notGreen = "CI is green but GitHub says that a check is not"

    /// The reason in the outcomes of Auto Merge.
    var stepReason: String {
        switch self {
        case .base: "other base"
        case .stagingPaused: "staging paused"
        case .unresolvedThreads: "open thread"
        case .missingLabel: "label missing"
        case .missingBaseLabel: "base label missing"
        case .unknownMethod: "unknown method"
        case .draft, .ciFailing, .ciRunning, .noChecks, .notApproved, .mergeState: text
        }
    }

    /// The reason in When of the Workflow page.
    var noticeReason: String {
        switch self {
        case .notApproved: "not approved"
        case .missingBaseLabel: "label missing"
        case .unresolvedThreads: "open review thread"
        case .unknownMethod: "unknown merge method"
        case .mergeState("UNSTABLE"): Self.notGreen
        default: stepReason
        }
    }
}
