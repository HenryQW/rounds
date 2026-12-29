@testable import AutoGit
@testable import AutoGitCore
import Foundation
@testable import RoundsUI
import Testing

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

private func events(_ routes: [EventRoute], command: [String] = Orca.command, autoMerge: Bool = true) -> ConfigFields {
    var c = mergeConfig { $0.enabled = autoMerge }
    c.events = EventSettings(command: command, routes: routes)
    return c
}

private let builder = EventRoute(repo: "acme/*", recipient: "bot:Builder")

/// What the real rules do with a notice: the check that stops it with its outcome, or nil when a bot gets it.
private func stop(_ kind: EventKind, _ p: PullRequest, _ c: ConfigFields) -> (check: String, outcome: String)? {
    if kind == .blocked {
        switch Events.decision(p, blocks: MergeRules.blocks(p, settings: c.merge), settings: c.merge) {
        case .wait: return ("CI", "Waits")
        case .clear: return (p.isDraft ? "Draft" : "Reason", "No notice")
        case .notify: break
        }
    }
    if c.events.recipient(repo: p.repo, base: p.base, kind: kind) != nil { return nil }
    guard let route = c.events.route(repo: p.repo, base: p.base) else { return ("Owner", "No notice") }
    return (route.enabled ? "Event" : "Route", "No notice")
}

@Test(arguments: [
    events([builder]),
    events([builder], autoMerge: false),
    events([builder, EventRoute(repo: "acme-labs/*", recipient: "bot:Reviewer", events: [.merged])]),
    events([EventRoute(repo: "acme/api", base: "dev", recipient: "bot:Reviewer"), builder]),
    // The off route takes each PR of acme, so the bot of the second route gets nothing.
    events([EventRoute(repo: "ACME/*", recipient: "bot:Off", enabled: false), EventRoute(repo: "acme/api", recipient: "bot:Hidden"),
            EventRoute(repo: "acme-labs/*", recipient: "bot:Reviewer")]),
    events([EventRoute(repo: "acme/*", recipient: "bot:Off", enabled: false)]),
    events([EventRoute(repo: "acme/*", recipient: "bot:None", events: [])]),
    events([]),
    events([builder], command: []),
])
func theWorkflowChartTellsWhatThePassSends(_ c: ConfigFields) {
    let chart = FlowChart.workflow(c)
    var stops: [String: Set<String>] = [:], told: Set<String> = []
    for repo in ["acme/api", "acme/web", "acme-labs/site", "hubot/tools"] {
        for p in ["dev", "main"].flatMap({ variants(repo, base: $0, labels: []) }) {
            for kind in EventKind.routable {
                let changes = kind == .blocked ? Events.changes(prs: [p], merges: [], config: c, at: .distantPast)
                    : Events.changes(prs: [], merges: [(p, error: kind == .merged ? nil : "no")], config: c, at: .distantPast)
                for case .queue(let notice, _) in changes { told.insert(notice.recipient) }
                if let s = stop(kind, p, c) { stops[s.check, default: []].insert(s.outcome) }
            }
        }
    }
    #expect(chart.end.isOff == told.isEmpty && chart.clock.isOff == told.isEmpty)
    guard !told.isEmpty else { return }
    // The PR rules do not decide Notice, Orca and Send: the record and the sweep do.
    let shown = Dictionary(uniqueKeysWithValues: chart.checks.map { ($0.part.title, Set($0.exits.map(\.outcome.title))) })
    #expect(shown.filter { !$0.value.isEmpty && !["Notice", "Orca", "Send"].contains($0.key) } == stops)
    #expect(Set(chart.end.phrase.components(separatedBy: ". ").map { "bot:" + $0.prefix { $0 != " " } }) == told)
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

@Test func theWorkflowChartNamesTheBotOrWhyNothingIsSent() {
    func end(_ c: ConfigFields) -> [String] { let e = FlowChart.workflow(c).end; return [e.title, e.detail] }
    func why(_ c: ConfigFields) -> String { FlowChart.workflow(c).clock.detail }
    let labs = EventRoute(repo: "acme-labs/*", recipient: "bot:Reviewer"), off = EventRoute(repo: "acme/*", recipient: "bot:Builder", enabled: false)
    #expect(end(events([builder])) == ["Builder", "The bot of acme gets it"])
    #expect(end(events([off, labs])) == ["Reviewer", "The bot of acme-labs gets it"])
    #expect(end(events([builder, labs]))[0] == "2 bots")
    #expect(why(events([builder], command: [])) == "The event command is empty")
    #expect(why(events([], command: [])) == "No owner is in the list")
    #expect(why(events([off])) == "Each route that gets a PR is off")
    // Only Orca's program makes a notice wait for Orca.
    #expect(FlowChart.workflow(events([builder])).checks.contains { $0.part.title == "Orca" })
    #expect(!FlowChart.workflow(events([builder], command: ["/bin/cat"])).checks.contains { $0.part.title == "Orca" })
}

/// A PR for Auto Merge that has this block; nil when such a PR cannot have it, or when it waits in the check CI.
private func forAutoMerge(with block: MergeBlock) -> PullRequest? {
    switch block {
    case .draft, .base, .notApproved, .missingLabel, .ciRunning, .mergeState("UNKNOWN"): nil
    case .stagingPaused: pr(base: "staging")
    case .ciFailing: pr { $0.rollupState = "FAILURE" }
    case .noChecks: pr { $0.rollupState = nil }
    case .mergeState(let state): pr { $0.mergeStateStatus = state }
    case .unresolvedThreads: pr { $0.unresolvedThreads = 1 }
    case .missingBaseLabel: pr(labels: ["ready"])
    case .unknownMethod: pr { $0.defaultMergeMethod = "ODD" }
    }
}

@Test func theReasonCheckNamesEachBlockThatSendsNoNotice() throws {
    var c = events([builder])
    c.merge.branches = [MergeBranch(base: "dev", label: "go"), MergeBranch(base: "staging")]
    (c.merge.stagingPaused, c.merge.requireLabel) = (true, "ready")
    var silent: Set<MergeCheck> = []
    for block in MergeCheck.allCases.flatMap({ $0.blocks(for: c.merge) }) {
        guard let p = forAutoMerge(with: block) else { continue }
        #expect(MergeRules.blocks(p, settings: c.merge).map(\.check) == [block.check])
        if case .clear = Events.changes(prs: [p], merges: [], config: c, at: .distantPast).first { silent.insert(block.check) }
    }
    let phrase = try #require(FlowChart.workflow(c).checks.first { $0.part.title == "Reason" }).part.phrase
    let words: [MergeCheck: String] = [.staging: "a pause of staging", .baseLabel: "a missing label of its base", .ci: "no checks",
                                       .mergeState: "merge state", .threads: "review thread", .method: "merge method"]
    #expect(Set(words.filter { phrase.contains($0.value) }.keys) == silent)
}
