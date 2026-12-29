@testable import AutoGit
@testable import AutoGitCore
import Foundation
@testable import RoundsUI
import Testing

/// The charts of the settings pages against the rules that a pass uses: a chart that disagrees with the pass fails here.

private func pr(_ repo: String = "acme/api", base: String = "dev", labels: [String] = ["ready", "go"], _ change: (inout PullRequest) -> Void = { _ in }) -> PullRequest {
    var p = PullRequest(repo: repo, number: 7, title: "fix", url: URL(string: "https://github.com/\(repo)/pull/7")!, base: base, isDraft: false,
                        updatedAt: .distantPast, reviewDecision: "APPROVED", approvals: 1, rollupState: "SUCCESS", linearKeys: [], headOid: "abc",
                        mergeStateStatus: "CLEAN", unresolvedThreads: 0, labels: labels, defaultMergeMethod: "SQUASH")
    change(&p)
    return p
}

/// One PR with no block of its own, and one for each other value of each field that a rule reads.
private func variants(_ repo: String, base: String, labels: [String]) -> [PullRequest] {
    let changes: [(inout PullRequest) -> Void] = [{ _ in }, { $0.isDraft = true }, { $0.unresolvedThreads = 2 }, { $0.defaultMergeMethod = "ODD" }]
        + [nil, "PENDING", "FAILURE"].map { v in { $0.rollupState = v } }
        + [nil, "CHANGES_REQUESTED"].map { v in { $0.reviewDecision = v } }
        + ["BEHIND", "DIRTY", "BLOCKED", "UNSTABLE", "UNKNOWN", "HAS_HOOKS"].map { v in { $0.mergeStateStatus = v } }
    return changes.map { pr(repo, base: base, labels: labels, $0) }
}

private func mergeConfig(_ change: (inout MergeSettings) -> Void) -> ConfigFields {
    var c = ConfigFields()
    c.merge.enabled = true
    change(&c.merge)
    return c
}

private let everyCondition = mergeConfig {
    $0.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "go")]
    ($0.stagingPaused, $0.requireLabel, $0.deleteBranch) = (true, "ready", true)
}

private func title(_ c: MergeCheck) -> String {
    switch c {
    case .draft: "Draft"
    case .staging: "Staging"
    case .base: "Base"
    case .ci: "CI"
    case .approval: "Approval"
    case .mergeState: "State"
    case .threads: "Threads"
    case .label: "Label"
    case .baseLabel: "By base"
    case .method: "Method"
    }
}

/// The checks that are on, each with "<outcome>: <reason>" for each reason that it gives.
private func exits(_ chart: FlowChart) -> [String: Set<String>] {
    Dictionary(uniqueKeysWithValues: chart.checks.filter { !$0.part.isOff }.map { check in
        (check.part.title, Set(check.exits.flatMap { e in e.reason.components(separatedBy: ", ").map { "\(e.outcome.title): \($0)" } }))
    })
}

@Test(arguments: [
    everyCondition,
    mergeConfig { _ in },
    mergeConfig { $0.branches = [] },
    mergeConfig { $0.allowWithoutChecks = true },
    mergeConfig { ($0.branches, $0.stagingPaused) = ([MergeBranch(base: "staging")], true) },
    // A pause with no staging base, and a base label that is the required label: neither is a check.
    mergeConfig { ($0.branches, $0.stagingPaused, $0.requireLabel) = ([MergeBranch(base: "dev", label: "ready")], true, "ready") },
])
func theAutoMergeChartGivesTheBlocksOfThePass(_ c: ConfigFields) {
    var given: [String: Set<String>] = [:]
    for base in ["dev", "staging", "other"] {
        for labels in [[], ["ready"], ["go"], ["ready", "go"]] {
            for block in variants("acme/api", base: base, labels: labels).flatMap({ MergeRules.blocks($0, settings: c.merge) }) {
                let outcome = switch RowMark.Tone(reason: block.text) {
                case .failed: "Failed"
                case .needsUser: "Needs you"
                default: "Waits"
                }
                // The words "clean" and "each other state" of the check cover a state that has no text of its own.
                let reason = block == .mergeState("HAS_HOOKS") ? "merge state not known yet" : block.chartReason(c.merge)
                given[title(block.check), default: []].insert("\(outcome): \(reason)")
            }
        }
    }
    #expect(exits(FlowChart.autoMerge(c)) == given)
}

@Test func theAutoMergeChartShowsTheSettings() {
    let all = FlowChart.autoMerge(everyCondition)
    #expect(all.checks.map(\.part.detail) == ["No", "Not staging", "dev, staging", "Green", "Approved", "Clean", "None", "ready", "go", "Known"])
    #expect(!all.clock.isOff && all.checks.allSatisfy { !$0.part.isOff } && all.next?.isOff == false)

    let few = FlowChart.autoMerge(mergeConfig { _ in })
    #expect(few.checks.filter(\.part.isOff).map(\.part.title) == ["Label"] && few.next?.isOff == true)

    let none = FlowChart.autoMerge(mergeConfig { $0.branches = [] })
    #expect(none.checks.first { $0.part.title == "Base" }?.part.detail == "No PR passes")

    var rule = everyCondition
    rule.merge.enabled = false
    let off = FlowChart.autoMerge(rule)
    #expect(off.clock.title == "Auto Merge is off")
    #expect((off.starts + [off.clock, off.end] + off.checks.map(\.part) + [off.next].compactMap(\.self)).allSatisfy { $0.isOff })
}
