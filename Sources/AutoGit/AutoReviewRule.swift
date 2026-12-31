import AutoGitCore
import RoundsUI

/// Auto Review as the five steps of its page, with the words for each outcome. The rules decide (`Pass.plan`,
/// `GitHubData.searchFields`).
struct AutoReviewRule: Equatable {
    enum Step: Int, CaseIterable { case who, place, skip, when, then }

    /// The next reasons do not stop a PR of `authors`: the rule for each commit then decides.
    static let requestOnly = "for a person only in On request: "

    let state: String
    let steps: [RuleStep]

    init(_ c: ConfigFields) {
        let s = c.approve, asksBot = !s.reviewer.isEmpty, runs = Pass.approveRuns(s, includeOff: false)
        state = !s.enabled ? SettingsView.offNote
            : s.authors.isEmpty && !s.readsRequests ? "Auto Review has no authors, so it looks at no PR."
            : s.needsBot ? "Auto Review has no bot, so it approves nothing and asks nobody."
            : Self.passes(c)

        func step(_ symbol: String, _ role: FlowChart.Role, _ name: String, _ outcomes: [RuleStep.Outcome] = []) -> RuleStep {
            RuleStep(FlowChart.Part(symbol, role, name, phrase: "", isOff: !runs), runs ? outcomes.filter { !$0.reasons.isEmpty } : [])
        }
        func outcome(_ part: FlowChart.Part, _ reasons: [String]) -> RuleStep.Outcome { .init(part, reasons.joined(separator: ", "), reasons: reasons) }

        let others = asksBot ? "people in neither list" : "people not in Authors"
        let stops = (s.skipDrafts ? ["draft"] : []) + ["your own PR"]
            + (s.excludeBases.isEmpty ? [] : [s.excludeBases.count == 1 ? "base \(s.excludeBases[0]) excluded" : "base excluded"])
            + (s.skipKeywords.isEmpty ? [] : ["keyword in the title or body"])
        let skipped: RuleStep.Outcome
        if asksBot {
            let needsNoReview = ["you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress", "request time not known"]
            skipped = .init(.skipped, (stops + ["a review that was sent or is queued"]).joined(separator: ", "),
                            reasons: stops + ["already sent", "queued", "\(Events.maxTries) tries failed"]
                                + (s.readsRequests ? ["\(Self.requestOnly)\(needsNoReview.joined(separator: ", "))"] : []))
        } else {
            // A pattern with "!" takes files out, so it is no path of its own.
            let hit = s.skipPaths.contains { !$0.hasPrefix("!") } ? ["changes a skip path"] : []
            skipped = outcome(.skipped, stops + (s.skipPaths.isEmpty ? [] : hit + ["files not known", "over 100 files"]))
        }
        let ci = ([.ciRunning, .ciFailing] + (s.approveWithoutChecks ? [] : [MergeBlock.noChecks])).map(\.text)

        steps = [
            step("person.2.fill", .start, "Who", [.init(.notLookedAt, "\(others), so they get no review; a PR older than 72\u{a0}h", reasons: [others, "older than 72\u{a0}h"])]),
            step("folder.fill", .check, "Where", [outcome(.notLookedAt, s.owners.isEmpty ? [] : ["other owner"]),
                                                  outcome(.skipped, s.repos.isEmpty ? [] : ["repository not in the list"])]),
            step("forward.fill", .check, "Skip if", [skipped]),
            step("hammer.fill", .check, "When", s.requireCIGreen ? [.init(.waits, ci.joined(separator: ", ") + ". The next pass checks again.", reasons: ci)] : []),
            step(asksBot ? "sparkles" : "checkmark", .done, "Then"),
        ]
    }

    static func passes(_ c: ConfigFields) -> String {
        "A pass runs every \(c.intervalMinutes == 1 ? "minute" : "\(c.intervalMinutes) min") while House Rules is started."
    }

    subscript(_ step: Step) -> RuleStep { steps[step.rawValue] }
}
