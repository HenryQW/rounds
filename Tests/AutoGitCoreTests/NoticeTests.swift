import Foundation
import Testing
@testable import AutoGitCore

private func pr(_ n: Int, rollup: String? = "SUCCESS", review: String? = "REVIEW_REQUIRED", merge: String = "BLOCKED",
                draft: Bool = false) -> PullRequest {
    var p = mergeablePR()
    p.number = n
    p.url = URL(string: "https://github.com/o/r/pull/\(n)")!
    p.rollupState = rollup
    p.reviewDecision = review
    p.mergeStateStatus = merge
    p.isDraft = draft
    return p
}

@Test func noticeCountsEachChangeAndThePRsThatChanged() {
    let before = [pr(1), pr(2), pr(3, review: "APPROVED", merge: "CLEAN")]
    let after = [pr(1, rollup: "ERROR", merge: "DIRTY"), pr(2, review: "CHANGES_REQUESTED"), pr(3, review: "APPROVED", merge: "CLEAN")]
    #expect(Notice.summary(before: before, after: after)
        == Notice(title: "2 PRs changed", body: "1 CI failing, 1 merge conflicts, 1 changes requested"))
    #expect(Notice.summary(before: [pr(1)], after: [pr(1, review: "APPROVED")])
        == Notice(title: "1 PR changed", body: "1 approved"))
}

@Test func noticeIgnoresNewDraftAndUnchangedPRs() {
    // A PR seen the first time, a draft, a state that stays failing, and a change to a state that does not count.
    let before = [pr(2, rollup: "FAILURE"), pr(3), pr(4)]
    let after = [pr(1, rollup: "FAILURE"), pr(2, rollup: "FAILURE"), pr(3, rollup: "FAILURE", draft: true), pr(4, rollup: "PENDING")]
    #expect(Notice.summary(before: before, after: after) == nil)
    #expect(Notice.summary(before: before, after: after, done: Notice.Done()) == nil)
}

@Test func noticeForAPass() {
    var done = Notice.Done()
    done.add(.merge(pr(5), arguments: []), error: nil)
    done.add(.approve(ApproveCandidate(number: 9, url: URL(string: "https://github.com/o/r/pull/9")!, repo: "o/r", author: "bob",
                                       isDraft: false, base: "dev", rollupState: "SUCCESS")), error: nil)
    done.add(.close(pr(6)), error: "HTTP 502")
    done.add(.skip(url: pr(7).url, who: "merge", reason: "draft", title: "x"), error: nil)
    // No PR change: the pass's actions.
    #expect(Notice.summary(before: [pr(1)], after: [pr(1)], done: done)
        == Notice(title: "Pass done", body: "1 approved, 1 merged, 1 error"))
    // With a change, the merged PR counts as a changed PR.
    #expect(Notice.summary(before: [pr(1)], after: [pr(1, rollup: "FAILURE")], done: done)
        == Notice(title: "2 PRs changed", body: "1 CI failing, 1 approved, 1 merged, 1 error"))
    #expect(Notice.summary(before: [], after: [], done: done, error: "gh: HTTP 502")
        == Notice(title: "Pass failed", body: "gh: HTTP 502"))
}

@Test func aConflictThatGoesUnknownAndBackIsNotNewsAgain() {
    var dirty = mergeablePR(); dirty.mergeStateStatus = "DIRTY"
    var unknown = dirty; unknown.mergeStateStatus = "UNKNOWN"
    let known = Notice.known([dirty], previous: [:])
    // Without the known state, UNKNOWN then DIRTY reads as a new conflict.
    #expect(Notice.summary(before: [unknown], after: [dirty]) != nil)
    #expect(Notice.summary(before: Notice.steady([unknown], known: Notice.known([unknown], previous: known)), after: [dirty]) == nil)
    // A conflict after CLEAN is news, also through UNKNOWN.
    var clean = dirty; clean.mergeStateStatus = "CLEAN"
    let k2 = Notice.known([unknown], previous: Notice.known([clean], previous: [:]))
    #expect(Notice.summary(before: Notice.steady([unknown], known: k2), after: [dirty])?.body == "1 merge conflicts")
}

@Test func noticeCountsThePRsThatTheReviewerGot() {
    var done = Notice.Done()
    done.add(.review(ApproveCandidate(number: 9, url: URL(string: "https://github.com/o/r/pull/9")!, repo: "o/r", author: "bob",
                                      isDraft: false, base: "dev", rollupState: "SUCCESS"), reviewer: "bot:Checker", reasons: []), error: nil)
    #expect(Notice.summary(before: [pr(1)], after: [pr(1)], done: done) == Notice(title: "Pass done", body: "1 queued for review"))
}
