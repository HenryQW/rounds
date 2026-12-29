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

/// The check and the words of the chart for a skip reason of a pass; nil for a reason that no check names.
private func shown(_ reason: String, _ s: ApproveSettings) -> (check: String, words: String)? {
    let reason = reason.hasPrefix("review requested; ") ? String(reason.dropFirst(18)) : reason
    return switch reason {
    case "your own PR": ("Author", reason)
    case "you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress", "request time not known": ("Approval", reason)
    case "repository not in the list": ("Repos", reason)
    case "draft": ("Draft", reason)
    case let r where r.hasPrefix("base ") && r.hasSuffix(" excluded"): ("Base", s.excludeBases.count == 1 ? reason : "base excluded")
    case let r where r.hasPrefix("title has ") || r.hasPrefix("body has "): ("Keyword", "keyword in the title or body")
    case "CI running", "CI failing", "no checks": ("CI", reason)
    case "changed files not known": ("Skip paths", "files not known")
    case "more than 100 changed files": ("Skip paths", "over 100 files")
    case let r where r.hasPrefix("changes "): ("Skip paths", "changes a skip path")
    case "review sent for this commit and base", "review sent for this request": ("Review", "already sent")
    case "review queued, not sent yet": ("Review", "queued")
    case "review not sent after 5 tries": ("Review", "5 tries failed")
    default: nil
    }
}

@Test(arguments: reviewConfigs)
func theAutoReviewChartTellsWhatThePassDoes(_ c: ConfigFields) throws {
    let chart = FlowChart.autoReview(c), (passing, changes) = theirs(c.approve)
    guard !chart.clock.isOff else {
        #expect((passing.isEmpty ? [Theirs()] : passing).allSatisfy { $0.plan(c).isEmpty })
        #expect(StartPlan.text(c).hasPrefix(chart.clock.title + ","))
        #expect((chart.starts + [chart.end] + chart.checks.map(\.part)).allSatisfy { $0.isOff })
        return
    }
    var given: [String: Set<String>] = [:], ends: Set<String> = [], risks = false
    /// The place in the chart of the check that stops the PR; nil when the plan acts on it.
    func stop(_ pr: Theirs) throws -> Int? {
        let plan = pr.plan(c)
        try #require(plan.count == 1)
        switch plan[0] {
        case .skip(_, _, let reason, _):
            let (check, words) = try #require(shown(reason, c.approve), "no check for: \(reason)")
            given[check, default: []].insert("\(check == "CI" ? "Waits" : "Skipped"): \(words)")
            let place: Int = try #require(chart.checks.firstIndex { $0.part.title == check && !$0.part.isOff }, "no check that is on for: \(reason)")
            #expect(chart.checks[place].only == nil || !pr.byAuthors, "a PR of Authors stops at a check of Requests: \(reason)")
            return place
        case .approve: ends.insert("Approve It")
        case .review(_, let reviewer, let reasons, _):
            ends.insert(String(reviewer.dropFirst(4)))
            if !reasons.isEmpty { risks = true }
        case .merge, .close: Issue.record("\(plan)")
        }
        return nil
    }
    for start in passing {
        let stopped = try stop(start)
        #expect(stopped == nil)
        let one = try changes.map { change in var pr = start; change(&pr); return try stop(pr) }
        for (i, a) in changes.enumerated() {
            for (j, b) in changes.enumerated().dropFirst(i + 1) {
                var pr = start, turned = start
                a(&pr); b(&pr)
                b(&turned); a(&turned)
                let first = try stop(pr), again = try stop(turned)
                // Two values of one field: only the last one counts.
                guard first == again else { continue }
                let places = [one[i], one[j]].compactMap(\.self)
                // A review that was sent waits for no CI, so its reason comes first (EVT-9).
                let isSent = pr.notice == .sent && places.min() == chart.checks.firstIndex { $0.part.title == "CI" }
                #expect(first == (isSent ? places.max() : places.min()), "not the first check of the chart: \(pr)")
            }
        }
    }
    #expect(exits(chart).filter { !["Owner", "Age"].contains($0.key) && !$0.value.isEmpty } == given)
    let review = chart.checks.first { $0.part.title == "Review" }?.part.phrase
    #expect(review?.hasSuffix("A review that was sent does not wait for CI.") != false)
    #expect(ends == [chart.end.title] && !chart.end.isOff && chart.other?.isOff == true)
    #expect(chart.checks.contains { $0.part.title == "Risk paths" } == risks)
}

@Test(arguments: reviewConfigs)
func theAutoReviewChartTellsWhatTheSearchFinds(_ c: ConfigFields) throws {
    let chart = FlowChart.autoReview(c), now = Date(timeIntervalSince1970: 1_800_000_000)
    guard !chart.clock.isOff else { return }
    let fields = GitHubData.searchFields(c.approve, now: now)
    func values(_ key: String, in name: String) -> [String] {
        fields.filter { $0.hasPrefix(name + "=") }.flatMap { $0.split(separator: " ") }.filter { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
    }
    for (start, name) in zip(chart.starts, ["q", "asks"]) {
        #expect(start.isOff == !fields.contains { $0.hasPrefix(name + "=") })
        if !start.isOff { #expect(values("author:", in: name).allSatisfy { start.phrase.contains($0) }) }
        let orgs = values("org:", in: name), owner = chart.checks[0].part
        if !start.isOff { #expect(owner.title == "Owner" && owner.isOff == orgs.isEmpty && orgs.allSatisfy { owner.phrase.contains($0) }) }
        for created in values("created:>=", in: name) {
            let hours = try Int(now.timeIntervalSince(Date(created, strategy: .iso8601)) / 3600)
            #expect(chart.checks[1].part.detail == "Under \(hours) h" && !chart.checks[1].part.isOff)
        }
    }
    #expect(chart.checks[...1].allSatisfy { $0.exits.map(\.outcome.title) == ["Not looked at"] })
}

@Test func theAutoReviewChartShowsTheNamesThatFit() {
    let few = FlowChart.autoReview(reviewConfig { everyRule(&$0); $0.requestAuthors = ["hubot"] })
    #expect(few.starts.map(\.title) == ["Authors: octocat, monalisa", "Requests: hubot"])
    #expect(few.checks.map(\.part.detail) == ["acme", "Under 72 h", "Not you", "Needed", "acme/api", "No", "Not main", "No WIP", "Green", "New", "Flagged"])
    let many = FlowChart.autoReview(reviewConfig {
        ($0.authors, $0.owners) = ((1...9).map { "octocat-\($0)" }, ["an-owner-with-a-long-name"])
    })
    #expect(many.starts[0].title == "Authors: 9 users" && many.checks[0].part.detail == "1 owner")
}

@Test func theAutoReviewChartSaysWhenAReviewWaits() {
    func end(_ command: [String]) -> FlowChart.Part {
        var c = reviewConfig { _ in }
        c.events.command = command
        return FlowChart.autoReview(c).end
    }
    #expect(end([]).detail == "Each review waits" && end([]).phrase.contains("command is empty"))
    #expect(end(Orca.command).detail == "Once for each commit or request" && end(Orca.command).phrase.contains("Orca is not running"))
    #expect(!end(["/bin/cat"]).phrase.contains("wait"))
}

@Test func anOutcomeTileHasItsReasonsInTheOrderOfTheChecks() {
    for chart in mergeConfigs.map(FlowChart.autoMerge) + eventConfigs.map(FlowChart.workflow) + reviewConfigs.map(FlowChart.autoReview) {
        for group in chart.groups {
            #expect(group.checks == Set(group.checks).sorted())
            #expect(group.reasons == group.checks.flatMap { i in chart.checks[i].exits.filter { $0.outcome == group.outcome }.map(\.reason) })
        }
        let on = chart.checks.filter { !$0.part.isOff }
        #expect(chart.groups.flatMap(\.checks).count == on.flatMap(\.exits).count)
    }
}
