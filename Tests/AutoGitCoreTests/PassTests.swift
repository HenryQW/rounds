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
