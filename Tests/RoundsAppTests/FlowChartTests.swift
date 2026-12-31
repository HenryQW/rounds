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

private func step(_ c: MergeCheck) -> AutoMergeRule.Step {
    switch c {
    case .staging, .base, .baseLabel: .place
    case .draft, .ci, .approval, .mergeState, .threads, .label, .method: .when
    }
}

private let mergeConfigs = [
    everyCondition,
    mergeConfig { _ in },
    mergeConfig { $0.branches = [] },
    mergeConfig { $0.allowWithoutChecks = true },
    mergeConfig { ($0.branches, $0.stagingPaused) = ([MergeBranch(base: "staging")], true) },
    // A pause with no staging base, and a base label that is the required label: neither is a check.
    mergeConfig { ($0.branches, $0.stagingPaused, $0.requireLabel) = ([MergeBranch(base: "dev", label: "ready")], true, "ready") },
]

@Test(arguments: mergeConfigs)
func theAutoMergeStepsGiveTheBlocksOfThePass(_ c: ConfigFields) {
    var given: [AutoMergeRule.Step: Set<String>] = [:]
    for base in ["dev", "staging", "other"] {
        for labels in [[], ["ready"], ["go"], ["ready", "go"]] {
            for block in variants("acme/api", base: base, labels: labels).flatMap({ MergeRules.blocks($0, settings: c.merge) }) {
                let outcome = switch RowMark.Tone(reason: block.text) {
                case .failed: "Failed"
                case .needsUser: "Needs you"
                default: "Waits"
                }
                // "Clean merge state" on the page covers a state that has no text of its own.
                let reason = block == .mergeState("HAS_HOOKS") ? "merge state not known yet" : block.stepReason(c.merge)
                given[step(block.check), default: []].insert("\(outcome): \(reason)")
            }
        }
    }
    let rule = AutoMergeRule(c)
    var told: [AutoMergeRule.Step: Set<String>] = [:]
    for step in AutoMergeRule.Step.allCases {
        for outcome in rule[step].outcomes {
            #expect(Set(outcome.reasons).count == outcome.reasons.count && outcome.reasons.allSatisfy { outcome.phrase.contains($0) })
            told[step, default: []].formUnion(outcome.reasons.map { "\(outcome.part.title): \($0)" })
        }
    }
    #expect(told == (c.merge.bases.isEmpty ? [:] : given))
    #expect(rule.steps.allSatisfy { $0.part.isOff == c.merge.bases.isEmpty })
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

private let eventConfigs = [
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
]

@Test(arguments: eventConfigs)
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

@Test func theAutoMergeStepsSayTheirWords() {
    func texts(_ step: AutoMergeRule.Step, _ c: ConfigFields) -> [String] { AutoMergeRule(c)[step].outcomes.map { "\($0.part.title) \($0.text)" } }
    #expect(texts(.place, everyCondition) == ["Waits other base, staging paused", "Needs you base label missing"])
    #expect(texts(.when, mergeConfig { _ in }) == [
        "Waits CI running, no checks, draft, needs approval, blocked by branch protection, merge state not known yet",
        "Needs you changes requested, behind base, open thread, unknown method",
        "Failed CI failing, merge conflicts, or CI is green but GitHub says that a check is not",
    ])
}

@Test func theStateOfAutoMergeSaysWhyNothingMerges() {
    let staging = [MergeBranch(base: "staging")], pass = "A pass runs every 10 min while House Rules is started. My PRs shows every reason."
    for (state, c) in [
        ("Off: the settings below have no effect.", mergeConfig { ($0.enabled, $0.branches) = (false, []) }),
        ("Auto Merge has no base branch, so it merges nothing.", mergeConfig { $0.branches = [] }),
        ("Staging is the only base branch and it is paused, so Auto Merge merges nothing.", mergeConfig { ($0.branches, $0.stagingPaused) = (staging, true) }),
        (pass, mergeConfig { $0.branches = staging }),
        (pass, everyCondition),
    ] { #expect(AutoMergeRule(c).state == state) }
    let off = AutoMergeRule(mergeConfig { $0.enabled = false })
    #expect(off.steps.allSatisfy { $0.part.isOff && $0.outcomes.isEmpty })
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

private func reviewConfig(_ change: (inout ApproveSettings) -> Void = { _ in }) -> ConfigFields {
    var c = ConfigFields()
    c.approve.authors = ["octocat", "monalisa"]
    c.approve.requestAuthors = ["hubot", "monalisa"]
    c.approve.reviewer = "bot:Checker"
    c.events.command = Orca.command
    change(&c.approve)
    return c
}

private func everyRule(_ s: inout ApproveSettings) {
    (s.owners, s.repos, s.excludeBases, s.skipKeywords, s.skipPaths) = (["acme"], ["acme/api"], ["main"], ["WIP"], ["db/**"])
}

private let reviewConfigs = [
    reviewConfig(everyRule),
    reviewConfig { everyRule(&$0); $0.reviewer = "" },
    reviewConfig { everyRule(&$0); $0.excludeBases.append("release"); $0.skipKeywords.append("hold"); $0.owners.append("acme-labs") },
    reviewConfig { ($0.skipDrafts, $0.requireCIGreen) = (false, false) },
    reviewConfig { ($0.skipDrafts, $0.requireCIGreen, $0.reviewer) = (false, false, "") },
    reviewConfig { $0.approveWithoutChecks = true },
    reviewConfig { $0.authors = [] },
    reviewConfig { $0.requestAuthors = [] },
    reviewConfig { ($0.reviewer, $0.requestAuthors) = ("", []) },
    reviewConfig { ($0.reviewer, $0.skipPaths) = ("", ["!docs/**"]) },
    reviewConfig { $0.enabled = false },
    reviewConfig { ($0.authors, $0.requestAuthors) = ([], []) },
    reviewConfig { ($0.authors, $0.reviewer) = ([], "") },
    reviewConfig { $0.reviewer = ApproveSettings.noBot },
]

/// A teammate's PR that passes every rule, and what the record has about it.
private struct Theirs {
    enum Notice: CaseIterable { case none, sent, queued, failed }
    var byAuthors = true, author = "monalisa", repo = "acme/api", base = "dev", title = "Add a widget", body = "", draft = false
    var rollup: String? = "SUCCESS", files: [String]? = ["src/a.swift"], count = 1, request: ReviewRequest?, notice = Notice.none

    func plan(_ c: ConfigFields) -> [Pass.Action] {
        let url = URL(string: "https://github.com/\(repo)/pull/7")!
        let pr = ApproveCandidate(number: 7, url: url, repo: repo, author: author, isDraft: draft, base: base, headOid: "a1", rollupState: rollup,
                                  title: title, body: body, files: files, changedFiles: files == nil ? nil : count, byAuthors: byAuthors, request: request)
        var asked: [String: EventNotice] = [:]
        if notice != .none, case .queue(let payload, let state) = Events.review(pr, reviewer: "bot:Checker", reasons: [], requestedAt: request?.at, config: c, at: .distantPast) {
            asked[EventNotice.pr(repo: repo, number: 7)] = EventNotice(repo: repo, number: 7, state: state, payload: payload, tries: notice == .failed ? Events.maxTries : 0,
                                                                       at: .distantPast, sentAt: notice == .sent ? .distantPast : nil)
        }
        return Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [pr]), config: c, asked: asked)
    }
}

private func theirs(_ s: ApproveSettings) -> (passing: [Theirs], changes: [(inout Theirs) -> Void]) {
    let asked = ReviewRequest(at: Date(timeIntervalSince1970: 1_798_622_142))
    var passing = s.authors.isEmpty ? [] : [Theirs()]
    if s.readsRequests {
        passing.append(Theirs(byAuthors: false, request: asked))
        if !s.authors.isEmpty { passing.append(Theirs(request: ReviewRequest(at: asked.at, reviewedBefore: true))) }
    }
    let long = (1...100).map { "src/\($0).swift" }
    var changes: [(inout Theirs) -> Void] = [{ $0.author = "Me" }, { $0.repo = "acme/web" }, { $0.draft = true }, { $0.title = "wip" }, { $0.body = "On HOLD" }, { $0.body = "WIP" }]
    changes += ["main", "release"].map { v in { $0.base = v } }
    changes += [nil, "PENDING", "FAILURE"].map { v in { $0.rollup = v } }
    changes += [{ ($0.files, $0.count) = (["db/1.sql"], 1) }, { $0.files = nil }, { ($0.files, $0.count) = (long, 101) }]
    changes += [{ $0.request?.approvedByUser = true }, { $0.request?.enoughApprovals = true }, { $0.request?.changesAskedByUser = true },
                { $0.request?.reviewInProgress = true }, { $0.request?.at = nil }]
    changes += Theirs.Notice.allCases.map { v in { $0.notice = v } }
    return (passing, changes)
}

private let onRequestOnly = ["you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress", "request time not known"]

private func shown(_ reason: String, _ s: ApproveSettings) -> (step: AutoReviewRule.Step, words: String)? {
    let reason = reason.hasPrefix("review requested; ") ? String(reason.dropFirst(18)) : reason
    return switch reason {
    case "your own PR", "draft", "you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress",
         "request time not known": (.skip, reason)
    case "repository not in the list": (.place, reason)
    case let r where r.hasPrefix("base ") && r.hasSuffix(" excluded"): (.skip, s.excludeBases.count == 1 ? reason : "base excluded")
    case let r where r.hasPrefix("title has ") || r.hasPrefix("body has "): (.skip, "keyword in the title or body")
    case "CI running", "CI failing", "no checks": (.when, reason)
    case "changed files not known": (.skip, "files not known")
    case "more than 100 changed files": (.skip, "over 100 files")
    case let r where r.hasPrefix("changes "): (.skip, "changes a skip path")
    case "review sent for this commit and base", "review sent for this request": (.skip, "already sent")
    case "review queued, not sent yet": (.skip, "queued")
    case "review not sent after 5 tries": (.skip, "5 tries failed")
    default: nil
    }
}

@Test(arguments: reviewConfigs)
func theAutoReviewStepsTellWhatThePassDoes(_ c: ConfigFields) throws {
    let rule = AutoReviewRule(c), (passing, changes) = theirs(c.approve)
    guard Pass.approveRuns(c.approve, includeOff: false) else {
        #expect((passing.isEmpty ? [Theirs()] : passing).allSatisfy { $0.plan(c).isEmpty })
        #expect(rule.state.hasPrefix(c.approve.enabled ? String(StartPlan.text(c).prefix { $0 != "," }) : "Off: "))
        #expect(rule.steps.allSatisfy { $0.part.isOff && $0.outcomes.isEmpty })
        return
    }
    #expect(rule.state == "A pass runs every \(c.intervalMinutes) min while House Rules is started." && rule.steps.allSatisfy { !$0.part.isOff })
    var given: [AutoReviewRule.Step: Set<String>] = [:], approves: Set<Bool> = []
    func run(_ pr: Theirs) throws {
        let plan = pr.plan(c)
        try #require(plan.count == 1)
        switch plan[0] {
        case .skip(_, _, let reason, _):
            let (step, words) = try #require(shown(reason, c.approve), "no step for: \(reason)")
            let only = onRequestOnly.contains(words) ? AutoReviewRule.requestOnly : ""
            #expect(only.isEmpty || !pr.byAuthors)
            given[step, default: []].insert("\(step == .when ? "Waits" : "Skipped"): \(only)\(words)")
        case .approve: approves.insert(true)
        case .review: approves.insert(false)
        case .merge, .close: Issue.record("\(plan)")
        }
    }
    for start in passing {
        try run(start)
        for a in changes {
            for b in changes {
                var pr = start
                a(&pr); b(&pr)
                try run(pr)
            }
        }
    }
    var told: [AutoReviewRule.Step: Set<String>] = [:]
    for step in AutoReviewRule.Step.allCases {
        for outcome in rule[step].outcomes where outcome.part.title != "Not looked at" {
            #expect(Set(outcome.reasons).count == outcome.reasons.count && outcome.reasons.allSatisfy { outcome.phrase.contains($0) })
            let only = AutoReviewRule.requestOnly
            let each = outcome.reasons.flatMap { $0.hasPrefix(only) ? $0.dropFirst(only.count).components(separatedBy: ", ").map { only + $0 } : [$0] }
            told[step, default: []].formUnion(each.map { "\(outcome.part.title): \($0)" })
        }
    }
    #expect(told == given)
    #expect(approves == [rule[.then].part.symbol == "checkmark"])
}

@Test(arguments: reviewConfigs)
func theAutoReviewStepsTellWhatTheSearchFinds(_ c: ConfigFields) throws {
    let rule = AutoReviewRule(c), now = Date(timeIntervalSince1970: 1_800_000_000)
    guard Pass.approveRuns(c.approve, includeOff: false) else { return }
    let fields = GitHubData.searchFields(c.approve, now: now)
    func values(_ key: String, in name: String = "") -> Set<String> {
        Set(fields.filter { $0.hasPrefix(name) }.flatMap { $0.split(separator: " ") }.filter { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) })
    }
    func unseen(_ step: AutoReviewRule.Step) -> [String] { rule[step].outcomes.filter { $0.part.title == "Not looked at" }.flatMap(\.reasons) }
    let hours = try values("created:>=").map { try Int(now.timeIntervalSince(Date($0, strategy: .iso8601)) / 3600) }
    let asks = !values("author:", in: "asks=").isEmpty
    #expect(asks == c.approve.readsRequests)
    #expect(unseen(.who) == [c.approve.reviewer.isEmpty ? "people not in Authors" : "people in neither list"] + Set(hours).map { "older than \($0)\u{a0}h" })
    #expect(unseen(.place) == (values("org:").isEmpty ? [] : ["other owner"]))
    #expect([.skip, .when, .then].allSatisfy { unseen($0).isEmpty })
}

@Test func theShortTextOfAStepFollowsTheSettings() {
    func text(_ step: AutoReviewRule.Step, _ change: (inout ApproveSettings) -> Void) -> [String] { AutoReviewRule(reviewConfig(change))[step].outcomes.map(\.text) }
    #expect(text(.skip) { _ in } == ["draft, your own PR, a review that was sent or is queued"])
    #expect(text(.skip) { $0.skipDrafts = false } == ["your own PR, a review that was sent or is queued"])
    #expect(text(.skip) { everyRule(&$0); $0.reviewer = "" }
        == ["draft, your own PR, base main excluded, keyword in the title or body, changes a skip path, files not known, over 100 files"])
    #expect(text(.when) { _ in } == ["CI running, CI failing, no checks. The next pass checks again."])
    #expect(text(.when) { $0.requireCIGreen = false }.isEmpty && text(.place) { _ in }.isEmpty)
}

@Test func anOutcomeTileHasItsReasonsInTheOrderOfTheChecks() {
    for chart in eventConfigs.map(FlowChart.workflow) {
        for group in chart.groups {
            #expect(group.checks == Set(group.checks).sorted())
            #expect(group.reasons == group.checks.flatMap { i in chart.checks[i].exits.filter { $0.outcome == group.outcome }.map(\.reason) })
        }
        let on = chart.checks.filter { !$0.part.isOff }
        #expect(chart.groups.flatMap(\.checks).count == on.flatMap(\.exits).count)
    }
}
