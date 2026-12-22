import Foundation
import Testing
@testable import AutoGitCore

private func candidate(_ n: Int, draft: Bool = false) -> ApproveCandidate {
    ApproveCandidate(number: n, url: URL(string: "https://github.com/o/r/pull/\(n)")!, repo: "o/r", author: "alice",
                     isDraft: draft, base: "dev", rollupState: "SUCCESS")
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

@Test func performWritesEachActionThenStopsWhenItsRecordFails() async {
    let skip = Pass.Action.skip(url: URL(string: "https://github.com/o/r/pull/3")!, who: "alice", reason: "draft", title: "")
    let plan: [Pass.Action] = [skip, .approve(candidate(1)), .approve(candidate(2))]
    var writes: [[String]] = []
    var errors: [String?] = []
    let stop = await Pass.perform(plan, reviewBody: "ok", write: { writes.append($0); return "HTTP 422" }) { _, error in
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

private func theirs(_ n: Int = 1, author: String = "alice", draft: Bool = false, base: String = "dev", head: String = "a1",
                    rollup: String? = "SUCCESS", title: String = "Add a widget", files: [String] = ["src/a.swift"]) -> ApproveCandidate {
    var pr = ApproveCandidate(number: n, url: URL(string: "https://github.com/o/r/pull/\(n)")!, repo: "o/r", author: author,
                              isDraft: draft, base: base, headOid: head, headRef: "alice/widget", rollupState: rollup, title: title)
    pr.files = files
    pr.changedFiles = files.count
    return pr
}

private func lines(_ prs: [ApproveCandidate], _ c: ConfigFields = reviewConfig(), asked: Set<String> = []) -> [String] {
    Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: prs), config: c, asked: asked)
        .map { $0.line(done: false) }
}

@Test func aReviewerGetsAPassingPRInPlaceOfTheApproval() async {
    let plan = Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [],
                               approveCandidates: [theirs(files: ["db/1.sql", "src/a.swift"])]), config: reviewConfig())
    guard plan.count == 1, case .review(let pr, let reviewer, let reasons) = plan[0] else { Issue.record("no review"); return }
    #expect(pr.number == 1 && reviewer == "bot:Checker" && reasons == ["changes db/1.sql"])
    #expect(plan[0].line(done: true) == "asked bot:Checker to review https://github.com/o/r/pull/1 (alice)")
    #expect(plan[0].line(done: false) == "would ask bot:Checker to review https://github.com/o/r/pull/1 (alice)")
    var writes = 0, recorded = 0
    _ = await Pass.perform(plan, reviewBody: "ok", write: { _ in writes += 1; return nil }) { _, _ in recorded += 1; return true }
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
    #expect(lines([theirs(files: ["db/1.sql"]), theirs(2)], c, asked: ["o/r#2 review a1 dev"]) == [
        "skip https://github.com/o/r/pull/1 (alice): changes db/1.sql",
        "would approve https://github.com/o/r/pull/2 (alice)",
    ])
}

@Test func theReviewerIsAskedOnceForEachHeadAndBase() {
    let asked: Set = ["o/r#1 review a1 dev"]
    let already = "skip https://github.com/o/r/pull/1 (alice): already asked for this commit and base"
    #expect(lines([theirs()], asked: asked) == [already])
    #expect(lines([theirs(title: "Add two widgets")], asked: asked) == [already])
    for pr in [theirs(head: "b2"), theirs(base: "release")] {
        #expect(lines([pr], asked: asked) == ["would ask bot:Checker to review https://github.com/o/r/pull/1 (alice)"])
    }
}

@Test func theUsersOwnPRInTheAuthorListIsNeverAsked() {
    #expect(lines([theirs(author: "Me")]) == ["skip https://github.com/o/r/pull/1 (Me): your own PR"])
}
