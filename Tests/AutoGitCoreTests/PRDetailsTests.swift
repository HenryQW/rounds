import Foundation
import Testing
@testable import AutoGitCore

private func reply(contexts: String = "[]", reviews: String = "[]", requests: String = "[]",
                   threads: String = "[]", total: Int? = nil) -> Data {
    Data("""
    {"data": {"repository": {"pullRequest": {
      "commits": {"nodes": [{"commit": {"oid": "abc123", "statusCheckRollup": {"contexts": {"totalCount": \(total.map(String.init) ?? "null"), "nodes": \(contexts)}}}}]},
      "latestReviews": {"nodes": \(reviews)},
      "reviewRequests": {"nodes": \(requests)},
      "reviewThreads": {"nodes": \(threads)}}}}}
    """.utf8)
}

@Test func checksGroupIntoFailedRunningAndPassed() throws {
    let contexts = """
    [{"__typename": "CheckRun", "name": "unit-tests", "status": "COMPLETED", "conclusion": "FAILURE", "detailsUrl": "https://example.com/1"},
     {"__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "TIMED_OUT", "detailsUrl": null},
     {"__typename": "CheckRun", "name": "deploy", "status": "COMPLETED", "conclusion": "ACTION_REQUIRED", "detailsUrl": null},
     {"__typename": "CheckRun", "name": "e2e", "status": "IN_PROGRESS", "conclusion": null, "detailsUrl": "https://example.com/2"},
     {"__typename": "CheckRun", "name": "queued", "status": "QUEUED", "conclusion": null, "detailsUrl": null},
     {"__typename": "CheckRun", "name": "build", "status": "COMPLETED", "conclusion": "SUCCESS", "detailsUrl": null},
     {"__typename": "CheckRun", "name": "docs", "status": "COMPLETED", "conclusion": "SKIPPED", "detailsUrl": null},
     {"__typename": "StatusContext", "context": "ci/legacy", "state": "ERROR", "targetUrl": "https://example.com/3"},
     {"__typename": "StatusContext", "context": "ci/wait", "state": "EXPECTED", "targetUrl": null},
     {"__typename": "StatusContext", "context": "ci/ok", "state": "SUCCESS", "targetUrl": null}]
    """
    let d = try PRDetails.parse(reply(contexts: contexts))
    #expect(d.headOid == "abc123")
    #expect(d.failed.map(\.name) == ["unit-tests", "lint", "deploy", "ci/legacy"])
    #expect(d.failed.first?.url == URL(string: "https://example.com/1"))
    #expect(d.running.map(\.name) == ["e2e", "queued", "ci/wait"])
    #expect(d.passed == 3)
}

@Test func requestedReviewersArePendingAndReplaceTheirOldReview() throws {
    let reviews = """
    [{"author": {"login": "bob"}, "state": "CHANGES_REQUESTED"}, {"author": {"login": "Carol"}, "state": "APPROVED"},
     {"author": null, "state": "APPROVED"}]
    """
    let requests = """
    [{"requestedReviewer": {"__typename": "User", "login": "carol"}}, {"requestedReviewer": {"__typename": "Team", "name": "web"}},
     {"requestedReviewer": null}]
    """
    let d = try PRDetails.parse(reply(reviews: reviews, requests: requests,
                                      threads: """
                                      [{"isResolved": false, "isOutdated": false}, {"isResolved": true, "isOutdated": false},
                                       {"isResolved": false, "isOutdated": true}, {"isResolved": false, "isOutdated": false}]
                                      """))
    #expect(d.reviews == [.init(login: "bob", state: "CHANGES_REQUESTED"), .init(login: "carol", state: "PENDING"),
                          .init(login: "web", state: "PENDING")])
    #expect(d.reviews.map(\.tone) == [.needsUser, .muted, .muted])
    #expect(d.reviews.first?.text == "changes requested")
    #expect(d.unresolvedThreads == 2)
}

@Test func noChecksAndMissingPR() throws {
    let none = Data(#"{"data": {"repository": {"pullRequest": {"commits": {"nodes": [{"commit": {"oid": "a", "statusCheckRollup": null}}]}, "latestReviews": {"nodes": []}, "reviewRequests": {"nodes": []}, "reviewThreads": {"nodes": []}}}}}"#.utf8)
    #expect(try PRDetails.parse(none) == PRDetails(headOid: "a"))
    #expect(throws: GitHubData.QueryError.self) { try PRDetails.parse(Data(#"{"data": {"repository": null}}"#.utf8)) }
    #expect(throws: GitHubData.QueryError.self) {
        try PRDetails.parse(Data(#"{"data": null, "errors": [{"message": "Could not resolve"}]}"#.utf8))
    }
}

@Test func argumentsSplitTheRepo() {
    let args = PRDetails.arguments(repo: "acme/web", number: 881)
    #expect(args.suffix(6) == ["-f", "owner=acme", "-f", "name=web", "-F", "number=881"])
}

@Test func cacheFetchesForANewCommitAfterAMinuteAndAfterAFailure() {
    let url = URL(string: "https://github.com/acme/web/pull/881")!, t0 = Date(timeIntervalSince1970: 1_000_000)
    var cache = PRDetailsCache()
    #expect(cache.needsFetch(url, head: "a", now: t0))
    cache.set(.loading, url, head: "a")
    #expect(!cache.needsFetch(url, head: "a", now: t0))
    cache.set(.loaded(PRDetails(headOid: "a"), at: t0), url, head: "a")
    #expect(!cache.needsFetch(url, head: "a", now: t0.addingTimeInterval(59)))
    #expect(cache.needsFetch(url, head: "a", now: t0.addingTimeInterval(60)))
    #expect(cache.needsFetch(url, head: "b", now: t0))
    #expect(cache.entry(url, head: "b") == nil)
    cache.set(.failed("gh exited"), url, head: "b")
    #expect(cache.needsFetch(url, head: "b", now: t0))
    #expect(cache.entry(url, head: "a") == nil)
}

@Test func anEmptyCheckURLAndChecksPastTheFirstHundredDoNotBreakTheDetails() throws {
    let contexts = #"[{"__typename":"StatusContext","context":"ci/x","state":"FAILURE","targetUrl":""}]"#
    let d = try PRDetails.parse(reply(contexts: contexts, total: 130))
    #expect(d.failed == [PRDetails.Check(name: "ci/x", url: nil)])
    #expect(d.unseenChecks == 129)
}
