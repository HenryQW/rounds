import AutoGitCore
import RoundsUI

struct AutoMergeRule: Equatable {
    enum Step: Int, CaseIterable {
        case who, place, when, then

        fileprivate var checks: [MergeCheck] {
            switch self {
            case .who, .then: []
            case .place: [.base, .staging, .baseLabel]
            case .when: [.ci, .draft, .approval, .mergeState, .threads, .label, .method]
            }
        }
    }

    let state: String
    let steps: [RuleStep]

    init(_ c: ConfigFields) {
        let s = c.merge, runs = s.enabled && !s.bases.isEmpty
        state = !s.enabled ? SettingsView.offNote
            : s.bases.isEmpty ? "Auto Merge has no base branch, so it merges nothing."
            : s.isStagingPaused && Set(s.bases) == [MergeSettings.stagingBase] ? "Staging is the only base branch and it is paused, so Auto Merge merges nothing."
            : "\(AutoReviewRule.passes(c)) My PRs shows every reason."

        func step(_ step: Step, _ symbol: String, _ role: FlowChart.Role, _ name: String) -> RuleStep {
            RuleStep(FlowChart.Part(symbol, role, name, phrase: "", isOff: !runs), runs ? Self.outcomes(step.checks.flatMap { $0.blocks(for: s) }, s) : [])
        }
        steps = [step(.who, "person.fill", .start, "Who"), step(.place, "folder.fill", .check, "Where"),
                 step(.when, "hammer.fill", .check, "When"), step(.then, "arrow.triangle.merge", .merged, "Then")]
    }

    subscript(_ step: Step) -> RuleStep { steps[step.rawValue] }

    private static func outcomes(_ blocks: [MergeBlock], _ s: MergeSettings) -> [RuleStep.Outcome] {
        let notGreen = MergeBlock.mergeState("UNSTABLE").text
        return [FlowChart.Part.waits, .outcome(.needsUser), .outcome(.failed)].compactMap { part in
            let reasons = blocks.filter { .outcome(RowMark.Tone(reason: $0.text)) == part }.map { $0.stepReason(s) }
            guard !reasons.isEmpty else { return nil }
            let words = reasons.map { $0 == notGreen ? "or CI is green but GitHub says that a check is not" : $0 }
            return RuleStep.Outcome(part, words.joined(separator: ", "), reasons: reasons)
        }
    }
}

extension MergeBlock {
    func stepReason(_ s: MergeSettings) -> String {
        switch self {
        case .base: s.bases.isEmpty ? "no base branch" : "other base"
        case .stagingPaused: "staging paused"
        case .unresolvedThreads: "open thread"
        case .missingLabel: "label missing"
        case .missingBaseLabel: "base label missing"
        case .unknownMethod: "unknown method"
        case .draft, .ciFailing, .ciRunning, .noChecks, .notApproved, .mergeState: text
        }
    }
}
