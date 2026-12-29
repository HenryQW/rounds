import Foundation
import Testing
@testable import AutoGitCore

private func candidate(_ n: Int, draft: Bool = false, base: String = "dev") -> ApproveCandidate {
    ApproveCandidate(number: n, url: URL(string: "https://github.com/o/r/pull/\(n)")!, repo: "o/r", author: "alice",
                     isDraft: draft, base: base, rollupState: "SUCCESS")
}

private func snapshot() -> GitHubData.Snapshot {
    var blocked = mergeablePR()
    blocked.number = 8
    blocked.url = URL(string: "https://github.com/o/r/pull/8")!
    blocked.reviewDecision = "REVIEW_REQUIRED"
    return .init(user: GitHubUser(login: "me", avatarURL: nil), prs: [mergeablePR(), blocked],
                 approveCandidates: [candidate(1), candidate(2, draft: true)])
}

private func config(approve: Bool = true, merge: Bool = false) -> ConfigFields {
    var c = ConfigFields()
    c.approve.enabled = approve
    c.approve.authors = ["alice"]
    c.merge.enabled = merge
    return c
}

@Test func planApprovesAndSkipsWhenMergeIsOff() {
    let lines = Pass.plan(snapshot(), config: config()).map { $0.line(done: false) }
    #expect(lines == ["would approve https://github.com/o/r/pull/1 (alice)",
                      "skip https://github.com/o/r/pull/2 (alice): draft"])
}

@Test func planMergesWhenOn() {
    let actions = Pass.plan(snapshot(), config: config(approve: false, merge: true))
    #expect(actions.map { $0.line(done: true) } == [
        "merged https://github.com/o/r/pull/7 (merge)",
        "skip https://github.com/o/r/pull/8 (merge): needs approval",
    ])
    guard case .merge(_, let args) = actions[0] else { Issue.record(); return }
    #expect(args.contains("--match-head-commit"))
}

@Test func dryRunCanIncludeFunctionsThatAreOff() {
    #expect(Pass.plan(snapshot(), config: config(approve: false, merge: false)).isEmpty)
    #expect(Pass.plan(snapshot(), config: config(approve: false, merge: false), includeOff: true).count == 4)
}

@Test func noAuthorsMeansNoApprove() {
    var c = config()
    c.approve.authors = []
    #expect(!Pass.approveRuns(c.approve, includeOff: true))
    #expect(Pass.plan(snapshot(), config: c).isEmpty)
}

@Test func nextDueAddsInterval() {
    #expect(Pass.nextDue(last: nil, intervalMinutes: 10) == .distantPast)
    #expect(Pass.nextDue(last: Date(timeIntervalSince1970: 0), intervalMinutes: 10) == Date(timeIntervalSince1970: 600))
}

@Test func approveArgumentsUseBody() {
    let pr = ApproveCandidate(number: 5, url: URL(string: "https://github.com/o/r/pull/5")!, repo: "o/r", author: "alice", isDraft: false,
                              base: "dev", headOid: "a1", rollupState: "SUCCESS")
    let approve = ["api", "--method", "POST", "repos/o/r/pulls/5/reviews", "-f", "event=APPROVE", "-f", "commit_id=a1"]
    #expect(Pass.approveArguments(pr, body: "") == approve)
    #expect(Pass.approveArguments(pr, body: "LGTM") == approve + ["-f", "body=LGTM"])
}

@MainActor @Test func performWritesEachActionThenStopsWhenItsRecordFails() async {
    let skip = Pass.Action.skip(url: URL(string: "https://github.com/o/r/pull/3")!, who: "alice", reason: "draft", title: "")
    let plan: [Pass.Action] = [skip, .approve(candidate(1)), .approve(candidate(2))]
    var c = config()
    c.approve.reviewBody = "ok"
    var writes: [[String]] = []
    var errors: [String?] = []
    let stop = await Pass.perform(plan, config: c, settings: { (c, nil) }, off: { nil }, write: { writes.append($0); return "HTTP 422" }) { _, error in
        errors.append(error)
        return errors.count < 2
    }
    #expect(stop == "cannot write the record")
    // The skip writes nothing; the failed record of the first approval stops the second one.
    #expect(writes == [Pass.approveArguments(candidate(1), body: "ok")])
    #expect(errors == [nil, "HTTP 422"])
}

private func reviewConfig() -> ConfigFields {
    var c = config()
    c.approve.reviewer = "bot:Checker"
    c.approve.excludeBases = ["main"]
    c.approve.skipKeywords = ["WIP"]
    c.approve.skipPaths = ["db/**"]
    return c
}

private func noBotConfig() -> ConfigFields {
    var c = reviewConfig()
    c.approve.reviewer = ApproveSettings.noBot
    return c
}

private func theirs(_ n: Int = 1, author: String = "alice", draft: Bool = false, base: String = "dev", head: String = "a1",
                    rollup: String? = "SUCCESS", title: String = "Add a widget", files: [String] = ["src/a.swift"]) -> ApproveCandidate {
    var pr = ApproveCandidate(number: n, url: URL(string: "https://github.com/o/r/pull/\(n)")!, repo: "o/r", author: author,
                              isDraft: draft, base: base, headOid: head, headRef: "alice/widget", rollupState: rollup, title: title)
    pr.files = files
    pr.changedFiles = files.count
    return pr
}

private func lines(_ prs: [ApproveCandidate], _ c: ConfigFields = reviewConfig(), asked: [String: EventNotice] = [:]) -> [String] {
    Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: prs), config: c, asked: asked)
        .map { $0.line(done: false) }
}

private func sent(_ pr: ApproveCandidate) -> [String: EventNotice] {
    guard case .queue(let payload, let state) = Events.review(pr, reviewer: "bot:Checker", reasons: [], config: reviewConfig(), at: .now) else { return [:] }
    let notice = EventNotice(repo: pr.repo, number: pr.number, state: state, payload: payload, tries: 0, at: .now, sentAt: .now)
    return [EventNotice.pr(repo: pr.repo, number: pr.number): notice]
}

@Test func aReviewerGetsAPassingPRInPlaceOfTheApproval() async {
    let plan = Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [],
                               approveCandidates: [theirs(files: ["db/1.sql", "src/a.swift"])]), config: reviewConfig())
    guard plan.count == 1, case .review(let pr, let reviewer, let reasons, _) = plan[0] else { Issue.record("no review"); return }
    #expect(pr.number == 1 && reviewer == "bot:Checker" && reasons == ["changes db/1.sql"])
    #expect(plan[0].line(done: true) == "queued a review by bot:Checker of https://github.com/o/r/pull/1 (alice)")
    #expect(plan[0].line(done: false) == "would ask bot:Checker to review https://github.com/o/r/pull/1 (alice)")
    var writes = 0, recorded = 0
    _ = await Pass.perform(plan, config: reviewConfig(), settings: { (reviewConfig(), nil) }, off: { nil }, write: { _ in writes += 1; return nil }) { _, _ in recorded += 1; return true }
    #expect(writes == 0 && recorded == 1)
}

@Test func theOtherRulesStillSkipWithAReviewer() {
    let skip = "skip https://github.com/o/r/pull/1 (alice): "
    #expect(lines([theirs(draft: true)]) == [skip + "draft"])
    for pr in [theirs(base: "main"), theirs(title: "WIP widget"), theirs(rollup: "PENDING"), theirs(rollup: nil)] {
        var approve = reviewConfig()
        approve.approve.reviewer = ""
        #expect(lines([pr]) == lines([pr], approve))
        #expect(lines([pr]).first?.hasPrefix(skip) == true)
    }
}

@Test func withNoReviewerASkipPathStillSkipsAndNothingIsAsked() {
    var c = reviewConfig()
    c.approve.reviewer = ""
    #expect(lines([theirs(files: ["db/1.sql"]), theirs(2)], c, asked: sent(theirs(2))) == [
        "skip https://github.com/o/r/pull/1 (alice): changes db/1.sql",
        "would approve https://github.com/o/r/pull/2 (alice)",
    ])
}

@Test func theReviewerIsAskedOnceForEachHeadAndBase() {
    let asked = sent(theirs())
    let already = "skip https://github.com/o/r/pull/1 (alice): review sent for this commit and base"
    #expect(lines([theirs()], asked: asked) == [already])
    #expect(lines([theirs(title: "Add two widgets")], asked: asked) == [already])
    for pr in [theirs(head: "b2"), theirs(base: "release")] {
        #expect(lines([pr], asked: asked) == ["would ask bot:Checker to review https://github.com/o/r/pull/1 (alice)"])
    }
}

@Test func withNoBotPickedALivePassPlansNothingAndADryRunNamesNoBot() {
    let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [theirs()])
    #expect(Pass.plan(snap, config: noBotConfig()).isEmpty)
    #expect(!Pass.approveRuns(noBotConfig().approve, includeOff: false))
    #expect(Pass.plan(snap, config: noBotConfig(), includeOff: true).map { $0.line(done: false) }
        == ["would ask a bot to review https://github.com/o/r/pull/1 (alice)"])
}

@Test(arguments: ["", "bot:Checker"]) func theUsersOwnPRInTheAuthorListIsNeverAskedOrApproved(reviewer: String) {
    var c = reviewConfig()
    c.approve.reviewer = reviewer
    #expect(lines([theirs(author: "Me")], c) == ["skip https://github.com/o/r/pull/1 (Me): your own PR"])
}

@Test(arguments: ["", "bot:Checker"]) func aPRInARepositoryOutsideTheListIsNotAskedAndNotApproved(reviewer: String) {
    var c = reviewConfig()
    c.approve.reviewer = reviewer
    c.approve.repos = ["o/other"]
    #expect(lines([theirs()], c) == ["skip https://github.com/o/r/pull/1 (alice): repository not in the list"])
}

@Test func aRuleThatChangesDuringAPassStopsTheApprovalsLeft() async {
    var unlisted = config()
    unlisted.approve.repos = ["o/other"]
    let changed = "Auto Review settings changed during the pass"
    let changes: [(ConfigFields, String?, String)] = [
        (reviewConfig(), nil, changed), (noBotConfig(), nil, changed), (unlisted, nil, changed),
        (config(approve: false), nil, "Auto Review is off"),
        (ConfigFields(), "Cannot read the settings", "cannot read current Auto Review settings"),
    ]
    for (after, error, why) in changes {
        var now: (ConfigFields, String?) = (config(), nil)
        var writes = 0, lines: [String] = []
        _ = await Pass.perform([1, 2, 3].map { .approve(theirs($0)) }, config: config(), settings: { now }, off: { nil }, write: { _ in
            writes += 1
            now = (after, error)
            return nil
        }) { a, e in lines.append(e ?? a.line(done: true)); return true }
        #expect(writes == 1)
        #expect(lines.dropFirst() == ["skip https://github.com/o/r/pull/2 (alice): \(why)", "skip https://github.com/o/r/pull/3 (alice): \(why)"])
    }
}

@Test(arguments: ["", "merge-now"])
func pauseBlocksStagingInThePlanAndDisplaysWhy(label: String) throws {
    var staging = mergeablePR()
    staging.base = "staging"
    staging.labels = label.isEmpty ? [] : [label]
    var dev = mergeablePR()
    dev.number = 8
    dev.url = URL(string: "https://github.com/o/r/pull/8")!
    let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [staging, dev],
                                   approveCandidates: [candidate(1, base: "staging")])
    var c = config(merge: true)
    c.merge.branches.append(MergeBranch(base: "staging", label: label))
    let active = Pass.plan(snap, config: c)
    #expect(active.map { $0.line(done: false) } == [
        "would approve https://github.com/o/r/pull/1 (alice)",
        "would merge \(staging.url) (merge)",
        "would merge \(dev.url) (merge)",
    ])

    c.merge.stagingPaused = true
    let paused = Pass.plan(snap, config: c)
    #expect(paused == [active[0], .skip(url: staging.url, who: "merge", reason: "staging automatic merges paused", title: staging.title), active[2]])
    let dryRun = PRList.dryRun(Pass.plan(snap, config: c, includeOff: true), config: c, error: nil, at: Date())
    let skipped = try #require(dryRun.flatMap(\.rows).first { $0.url == staging.url })
    #expect(skipped.reasons.map(\.text) == ["Staging automatic merges paused"])
    let waiting = try #require(PRList.myPRs(snap.prs, config: c).first { $0.id == "waiting" })
    #expect(waiting.rows.first?.reasons == skipped.reasons)

    c.merge.stagingPaused = false
    #expect(Pass.plan(snap, config: c) == active)
    if !label.isEmpty {
        staging.labels = []
        #expect(MergeRules.blocks(staging, settings: c.merge) == [.missingBaseLabel(label: label, base: "staging")])
    }
}

@Test func pauseMatchesOnlyTheConfiguredStagingBranch() {
    var settings = MergeSettings()
    settings.bases = ["Staging", "release/staging"]
    settings.stagingPaused = true
    var pr = mergeablePR()
    pr.base = "staging"
    #expect(MergeRules.blocks(pr, settings: settings) == [.base("staging")])
    pr.base = "Staging"
    #expect(MergeRules.blocks(pr, settings: settings).isEmpty)
    pr.base = "release/staging"
    #expect(MergeRules.blocks(pr, settings: settings).isEmpty)
}

@MainActor @Test(arguments: [true, false])
func stagingIsCheckedAgainBeforeEachWrite(canRead: Bool) async throws {
    var first = mergeablePR()
    first.base = "staging"
    var second = first
    second.number = 8
    second.url = URL(string: "https://github.com/o/r/pull/8")!
    var dev = second
    dev.number = 9
    dev.url = URL(string: "https://github.com/o/r/pull/9")!
    dev.base = "dev"
    let approval = candidate(1)
    let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [first, second, dev], approveCandidates: [approval])
    var c = config(merge: true)
    c.merge.bases.append("staging")
    let plan = Pass.plan(snap, config: c)
    try #require(plan.count == 4)
    var current: (ConfigFields, String?) = (c, nil)
    var writes: [[String]] = []
    var lines: [String] = []
    let stopped = await Pass.perform(plan, config: c, settings: { current }, off: { nil }, write: { args in
        writes.append(args)
        if args.starts(with: ["pr", "merge", "7"]) {
            if canRead { current.0.merge.stagingPaused = true } else { current.1 = "Cannot read the settings" }
        }
        return nil
    }) { action, error in
        #expect(error == nil)
        lines.append(action.line(done: true))
        return true
    }
    let reason = canRead ? "staging automatic merges paused" : "cannot read current Auto Merge settings"
    #expect(stopped == nil)
    #expect(writes == [
        Pass.approveArguments(approval, body: ""),
        ["pr", "merge", "7", "-R", first.repo, "--squash", "--match-head-commit", first.headOid],
    ] + (canRead ? [["pr", "merge", "9", "-R", dev.repo, "--squash", "--match-head-commit", dev.headOid]] : []))
    #expect(lines == [plan[0].line(done: true), plan[1].line(done: true), "skip \(second.url) (merge): \(reason)",
                      canRead ? plan[3].line(done: true) : "skip \(dev.url) (merge): \(reason)"])
}

private let asked1 = Date(timeIntervalSince1970: 1_798_622_142)

private func requested(_ request: ReviewRequest = ReviewRequest(at: asked1), byAuthors: Bool = false, author: String = "carol", draft: Bool = false,
                       head: String = "a1", rollup: String? = "SUCCESS", title: String = "Add a widget") -> ApproveCandidate {
    var pr = theirs(author: author, draft: draft, head: head, rollup: rollup, title: title)
    (pr.byAuthors, pr.request) = (byAuthors, request)
    return pr
}

private func requestConfig() -> ConfigFields {
    var c = reviewConfig()
    c.approve.requestAuthors = ["carol"]
    return c
}

private func ask(_ pr: ApproveCandidate, _ c: ConfigFields = requestConfig(), asked: [String: EventNotice] = [:]) -> String {
    let plan = Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [pr]), config: c, includeOff: true, asked: asked)
    guard plan.count == 1 else { return "\(plan.count) actions" }
    return switch plan[0] {
    case .review(_, _, _, let at): "ask " + (at.map(Pass.stamp) ?? "for the commit")
    case .skip(_, _, let reason, _): reason
    default: "approve"
    }
}

@Test func aRequestStartsAReviewWithItsTimeAlsoWithNoAuthors() {
    #expect(ask(requested()) == "ask 2026-12-30T09:15:42Z")
    var c = requestConfig()
    c.approve.authors = []
    #expect(Pass.approveRuns(c.approve, includeOff: false) && ask(requested(), c) == "ask 2026-12-30T09:15:42Z")
}

@Test func aRequestWithNoReviewerApprovesNothing() {
    var c = requestConfig()
    c.approve.reviewer = ""
    #expect(ask(requested(), c) == "author not in the list")
    #expect(ask(requested(byAuthors: true), c) == "approve")
    c.approve.authors = []
    #expect(!Pass.approveRuns(c.approve, includeOff: true) && ask(requested(), c) == "0 actions")
    // No bot picked: only a dry run plans it.
    c.approve.reviewer = ApproveSettings.noBot
    #expect(!Pass.approveRuns(c.approve, includeOff: false) && ask(requested(), c) == "ask 2026-12-30T09:15:42Z")
}

@Test func theRulesOfAutoReviewHoldForARequest() {
    #expect(ask(requested(author: "Me")) == "your own PR")
    #expect(ask(requested(draft: true)) == "draft" && ask(requested(title: "WIP widget")) == "title has \"WIP\"")
    #expect(ask(requested(rollup: "PENDING")) == "review requested; CI running")
    #expect(ask(requested(rollup: "FAILURE")) == "review requested; CI failing")
    #expect(ask(requested(rollup: nil)) == "review requested; no checks")
    // The first review of a PR of the authors comes with or without the request.
    #expect(ask(requested(byAuthors: true, rollup: "PENDING")) == "CI running" && ask(requested(byAuthors: true)) == "ask for the commit")
    #expect(ask(requested(ReviewRequest(at: asked1, reviewedBefore: true), byAuthors: true, rollup: "PENDING")) == "review requested; CI running")
}

@Test func aRequestThatNeedsNoReviewSaysWhy() {
    let stops: [(ReviewRequest, String)] = [
        (ReviewRequest(at: nil, approvedByUser: true, enoughApprovals: true, changesAskedByUser: true, reviewInProgress: true), "you approved it already"),
        (ReviewRequest(at: nil, enoughApprovals: true, changesAskedByUser: true, reviewInProgress: true), "has enough approvals"),
        (ReviewRequest(at: nil, changesAskedByUser: true, reviewInProgress: true), "you asked for changes"),
        (ReviewRequest(at: nil, reviewInProgress: true), "you have a review in progress"),
        (ReviewRequest(at: nil), "request time not known"),
    ]
    for (request, why) in stops {
        var r = request
        r.reviewedBefore = true
        #expect(ask(requested(r)) == why && ask(requested(r, head: "b2")) == why)
        // For a PR of the authors, the rule for each commit still decides.
        #expect(ask(requested(r, byAuthors: true)) == "ask for the commit")
        #expect(ask(requested(r, byAuthors: true), asked: sent(requested(r, byAuthors: true))) == "review sent for this commit and base")
    }
}

@Test func aRequestIsUsedOneTime() {
    let again = ReviewRequest(at: asked1.addingTimeInterval(60), reviewedBefore: true)
    let used = sent(requested())
    #expect(ask(requested(), asked: used) == "review sent for this request")
    #expect(ask(requested(head: "b2"), asked: used) == "review sent for this request")
    #expect(ask(requested(head: "b2", rollup: "PENDING"), asked: used) == "review sent for this request")
    #expect(ask(requested(again), asked: used) == "ask 2026-12-30T09:16:42Z")
    #expect(ask(requested(again, rollup: "PENDING"), asked: used) == "review requested; CI running")
    let first = sent(requested(byAuthors: true)), both = requested(again, byAuthors: true)
    #expect(ask(requested(byAuthors: true), asked: first) == "review sent for this commit and base")
    #expect(ask(both, asked: first) == "ask 2026-12-30T09:16:42Z")
    #expect(ask(both, asked: sent(both)) == "review sent for this commit and base")
    #expect(ask(requested(again, byAuthors: true, head: "b2"), asked: sent(both)) == "ask for the commit")
}

/// CI runs again after the review was sent: the PR waits for nothing, so the reason is the review and not CI.
@Test(arguments: ["PENDING", "FAILURE", nil]) func aSentReviewDoesNotWaitForCI(rollup: String?) {
    let already = "review sent for this commit and base", ci = CI.block(rollup: rollup, allowWithoutChecks: false)!.text
    func plain(draft: Bool = false, head: String = "a1") -> ApproveCandidate {
        var pr = requested(byAuthors: true, draft: draft, head: head, rollup: rollup)
        pr.request = nil
        return pr
    }
    let later = ReviewRequest(at: asked1, reviewedBefore: true)
    #expect(ask(plain(), asked: sent(plain())) == already)
    #expect(ask(requested(rollup: rollup), asked: sent(requested())) == already)
    #expect(ask(requested(later, byAuthors: true, rollup: rollup), asked: sent(requested(later, byAuthors: true))) == already)
    // A block before CI is still first, a new commit and a new request still wait, and so does a review that is not sent.
    #expect(ask(plain(draft: true), asked: sent(plain())) == "draft")
    #expect(ask(plain(head: "b2"), asked: sent(plain())) == ci)
    #expect(ask(requested(later, byAuthors: true, head: "b2", rollup: rollup), asked: sent(requested(later, byAuthors: true))) == ci)
    #expect(ask(requested(later, rollup: rollup), asked: sent(requested(ReviewRequest(at: asked1.addingTimeInterval(-60))))) == "review requested; " + ci)
}
