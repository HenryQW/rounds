import AutoGitCore
import RoundsUI
import SwiftUI

/// A setting that Show Setting of a flow chart scrolls to; the raw value is `FlowChart.Part.setting`.
enum FlowSetting: String {
    case autoMerge, staging, noChecks, requireLabel, deleteBranch, mergeBases, baseLabel
}

extension View {
    /// The place that Show Setting scrolls to, and that VoiceOver reads next.
    func flowSetting(_ setting: FlowSetting, _ spoken: AccessibilityFocusState<FlowSetting?>.Binding) -> some View {
        id(setting).accessibilityFocused(spoken, equals: setting)
    }
}

/// The charts of the settings pages. The rules decide (`MergeCheck.blocks`); this file gives the words.
extension FlowChart {
    /// The chart of Auto Merge: its checks are those of `MergeRules.blocks`.
    static func autoMerge(_ c: ConfigFields) -> FlowChart {
        let s = c.merge, off = !s.enabled
        let checks = MergeCheck.allCases.compactMap { check -> Check? in
            let blocks = check.blocks(for: s)
            // An empty label shows as off; a check that a list or a pause adds shows only while it applies.
            guard !blocks.isEmpty || check == .label else { return nil }
            var part = check.part(s)
            part.isOff = off || blocks.isEmpty
            return Check(part, exits: exits(blocks, s))
        }
        let every = c.intervalMinutes == 1 ? "minute" : "\(c.intervalMinutes) minutes"
        return FlowChart(
            starts: [Part("person.fill", .start, "Your open PRs", "Each one, by itself", phrase: "Auto Merge checks each of your open PRs.", isOff: off)],
            clock: off
                ? Part("clock.fill", .start, "Auto Merge is off", "The chart shows what it does when it is on",
                       phrase: "Auto Merge is off. It merges no PR.", isOff: true, setting: .autoMerge)
                : Part("clock.fill", .start, "Every \(c.intervalMinutes) min", "while House Rules is started",
                       phrase: "A pass runs every \(every) while House Rules is started. The Schedule page sets the time."),
            note: "My PRs shows every reason\(off ? "" : ", and each pass checks again").",
            checks: checks,
            end: Part("arrow.triangle.merge", .merged, "Merged", "With the method of the repo",
                      phrase: "House Rules merges the PR with the method of its repo.", isOff: off),
            next: Part("trash.fill", .merged, "Delete the branch", s.deleteBranch ? "After the merge" : "",
                       phrase: s.deleteBranch ? "After the merge, House Rules deletes the branch." : "House Rules keeps the branch.",
                       isOff: off || !s.deleteBranch, setting: .deleteBranch))
    }

    /// One exit for each outcome. The tone of a reason gives the outcome, as in My PRs.
    private static func exits(_ blocks: [MergeBlock], _ s: MergeSettings) -> [Exit] {
        blocks.reduce(into: []) { out, block in
            let outcome = Part.outcome(RowMark.Tone(reason: block.text)), reason = block.chartReason(s)
            if let i = out.firstIndex(where: { $0.outcome == outcome }) {
                out[i].reason += ", " + reason
            } else {
                out.append(Exit(outcome, reason))
            }
        }
    }
}

extension FlowChart.Part {
    fileprivate init(_ symbol: String, _ role: FlowChart.Role, _ title: String, _ detail: String, phrase: String, isOff: Bool = false, setting: FlowSetting?) {
        self.init(symbol, role, title, detail, phrase: phrase, isOff: isOff, setting: setting?.rawValue)
    }

    fileprivate static let waits = Self("hourglass", .waits, "Waits", phrase: "The next pass checks it again.")

    fileprivate static func outcome(_ tone: RowMark.Tone) -> Self {
        switch tone {
        case .failed: Self("exclamationmark.triangle.fill", .failed, "Failed", phrase: "A check failed, or the PR has a merge conflict. Each pass checks it again.")
        case .needsUser: Self("exclamationmark.circle.fill", .needsYou, "Needs you", phrase: "The PR cannot merge until you act. Each pass checks it again.")
        case .running, .ready, .muted, .merged: .waits
        }
    }
}

extension MergeBlock {
    /// The reason in the chart: the text of My PRs, without the values that only a PR has.
    func chartReason(_ s: MergeSettings) -> String {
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

extension MergeCheck {
    fileprivate func part(_ s: MergeSettings) -> FlowChart.Part {
        func part(_ symbol: String, _ title: String, _ detail: String, _ phrase: String, _ setting: FlowSetting? = nil) -> FlowChart.Part {
            FlowChart.Part(symbol, .check, title, detail, phrase: phrase, setting: setting)
        }
        switch self {
        case .draft: return part("pencil", "Draft", "No", "The PR is not a draft.")
        case .staging:
            return part("pause.fill", "Staging", "Not staging", "The base is not staging, because automatic merges into staging are paused."
                + (Set(s.bases) == [MergeSettings.stagingBase] ? " No PR can pass now, because staging is the only base branch." : ""), .staging)
        case .base:
            let all = s.bases.joined(separator: ", ")
            return part("arrow.triangle.branch", "Base", s.bases.isEmpty ? "No PR passes" : s.bases.count > 2 ? "\(s.bases.count) branches" : all,
                        s.bases.isEmpty ? "No PR can pass, because the list of base branches is empty."
                            : "The PR goes into \(s.bases.formatted(.list(type: .or))).", .mergeBases)
        case .ci:
            return part("hammer.fill", "CI", "Green", "CI is green. A PR with no checks \(s.allowWithoutChecks ? "counts as green" : "is not green").", .noChecks)
        case .approval:
            return part("checkmark.seal.fill", "Approval", "Approved", "GitHub says that the PR is approved. A repo that needs no review does not give this.")
        case .mergeState:
            return part("arrow.trianglehead.2.clockwise", "State", "Clean", "The merge state on GitHub is clean. Each other state stops the merge.")
        case .threads: return part("text.bubble.fill", "Threads", "None", "The PR has no unresolved review thread on the current code.")
        case .label:
            return part("tag.fill", "Label", s.requireLabel.isEmpty ? "Off" : s.requireLabel,
                        s.requireLabel.isEmpty ? "Auto Merge asks for no label." : "The PR has the label \(s.requireLabel).", .requireLabel)
        case .baseLabel:
            let own = s.ownLabels
            return part("tag.square.fill", "By base", own.count == 1 ? own[0].label : "\(own.count) labels",
                        own.map { "A PR into \($0.base) has the label \($0.label)." }.joined(separator: " "), .baseLabel)
        case .method: return part("arrow.triangle.merge", "Method", "Known", "The merge method of the repo is merge, squash or rebase.")
        }
    }
}
