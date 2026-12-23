import Foundation
import Testing
@testable import AutoGitCore

/// `body` nil leaves the field out, as a query without bodies does.
private func mine(_ n: Int, updated: String, archived: Bool = false, reviews: String = "[]", rollup: String? = "SUCCESS",
                  threads: String = "[]", threadCount: Int? = nil, edited: String? = nil, body: String? = nil) -> String {
    let r = rollup.map { #"{"state": "\#($0)"}"# } ?? "null"
    let e = edited.map { #""\#($0)""# } ?? "null"
    let b = body.map { #""body": "\#($0)", "# } ?? ""
    let c = threadCount.map { #""totalCount": \#($0), "# } ?? ""
    return """
    {"id": "PR_\(n)", "lastEditedAt": \(e), \(b)"number": \(n), "title": "PR \(n)", "url": "https://github.com/o/r/pull/\(n)",
     "isDraft": false, "baseRefName": "dev", "headRefName": "henry/abc-\(n)-fix", "headRefOid": "sha\(n)",
     "updatedAt": "\(updated)", "reviewDecision": "APPROVED", "mergeStateStatus": "CLEAN",
     "repository": {"nameWithOwner": "o/r", "isArchived": \(archived), "viewerDefaultMergeMethod": "SQUASH"},
     "labels": {"nodes": [{"name": "automerge"}]}, "reviewThreads": {\(c)"nodes": \(threads)},
     "latestReviews": {"nodes": \(reviews)}, "commits": {"nodes": [{"commit": {"statusCheckRollup": \(r)}}]}}
    """
}

private let theirs = """
{"number": 3, "title": "Add audit log export", "updatedAt": "2026-12-07T09:00:00Z", "url": "https://github.com/o/r/pull/3", "isDraft": false, "baseRefName": "dev", "headRefOid": "c0ffee", "author": {"login": "alice"},
 "repository": {"nameWithOwner": "o/r"}, "latestReviews": {"nodes": [{"author": {"login": "me"}, "state": "COMMENTED"}]},
 "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "SUCCESS"}}}]}}
"""

private func response(_ prs: [String], search: [String]? = nil) -> Data {
    let s = search.map { #", "search": {"nodes": [\#($0.joined(separator: ","))]}"# } ?? ""
    return Data("""
    {"data": {"viewer": {"login": "me", "avatarUrl": "https://avatars.githubusercontent.com/u/1",
      "pullRequests": {"nodes": [\(prs.joined(separator: ","))]}}\(s)}}
    """.utf8)
}

private let resolvedThread = #"{"isResolved": true, "isOutdated": false}"#
private let currentThread = #"{"isResolved": false, "isOutdated": false}"#
private let outdatedThread = #"{"isResolved": false, "isOutdated": true}"#

@Test func parsesAccountAndMergeFields() throws {
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z",
                                                    threads: "[\(resolvedThread), \(currentThread)]")]))
    #expect(snap.user == GitHubUser(login: "me", avatarURL: URL(string: "https://avatars.githubusercontent.com/u/1")))
    let pr = try #require(snap.prs.first)
    #expect(pr.headOid == "sha1" && pr.mergeStateStatus == "CLEAN" && pr.unresolvedThreads == 1)
    #expect(pr.labels == ["automerge"] && pr.defaultMergeMethod == "SQUASH" && pr.ci == .passing)
    #expect(pr.linearKeys == ["ABC-1"])
    #expect(snap.approveCandidates.isEmpty)
}

@Test func threadsThatWereNotReadCountAsUnresolved() throws {
    // GitHub returns the first 100 threads; here 2 of 5, both resolved. The 3 that were not read block auto merge.
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z",
                                                    threads: "[\(resolvedThread), \(resolvedThread)]", threadCount: 5)]))
    let pr = try #require(snap.prs.first)
    #expect(pr.unresolvedThreads == 3)
    #expect(MergeRules.blocks(pr, settings: MergeSettings()).contains(.unresolvedThreads(3)))
    #expect(GitHubData.query(withApprove: false, withBodies: false).contains("reviewThreads(first: 100) { totalCount"))
}

@Test(arguments: [
    ([outdatedThread], []),
    ([currentThread], ["1 unresolved review thread"]),
    ([outdatedThread, currentThread, resolvedThread, currentThread], ["2 unresolved review threads"]),
]) func onlyACurrentUnresolvedThreadBlocksTheMerge(threads: [String], reasons: [String]) throws {
    var c = ConfigFields()
    c.merge.enabled = true
    c.events = EventSettings(command: ["/usr/local/bin/notify-agent"], routes: [EventRoute(repo: "o/*", recipient: "team")])
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z",
                                                    threads: "[\(threads.joined(separator: ","))]")]))
    let pr = try #require(snap.prs.first)
    let args = try #require(MergeRules.ghArguments(pr, settings: c.merge))
    #expect(Pass.plan(snap, config: c) == [reasons.isEmpty ? .merge(pr, arguments: args)
        : .skip(url: pr.url, who: "merge", reason: reasons.joined(), title: pr.title)])
    let notices = Events.changes(prs: snap.prs, merges: [], config: c, at: .now).map { change -> [String] in
        if case .queue(let p, _) = change { p.reasons } else { [] }
    }
    #expect(notices == (reasons.isEmpty ? [] : [reasons]))
}

@Test func archivedReposDropAndNewestFirst() throws {
    let snap = try GitHubData.parse(response([
        mine(1, updated: "2026-12-05T10:00:00Z"), mine(2, updated: "2026-12-07T10:00:00Z", rollup: "FAILURE"),
        mine(3, updated: "2026-12-06T10:00:00Z"), mine(4, updated: "2026-12-08T10:00:00Z", archived: true),
    ]))
    #expect(snap.prs.map(\.number) == [2, 3, 1])
}

@Test func approvalsCountDistinctApprovers() throws {
    let reviews = """
    [{"state": "APPROVED", "author": {"login": "alice"}}, {"state": "APPROVED", "author": {"login": "Alice"}},
     {"state": "CHANGES_REQUESTED", "author": {"login": "bob"}}, {"state": "APPROVED", "author": null},
     {"state": "APPROVED", "author": {"login": "dave"}}]
    """
    let pr = try #require(GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z", reviews: reviews)])).prs.first)
    #expect(pr.approvals == 2)
    #expect(pr.approvers == ["alice", "dave"] && pr.headRef == "henry/abc-1-fix" && pr.author == "me")
}

@Test func parsesApproveCandidatesAndSkipsNonPRHits() throws {
    let snap = try GitHubData.parse(response([], search: [theirs, "{}"]))
    let c = try #require(snap.approveCandidates.first)
    #expect(snap.approveCandidates.count == 1)
    #expect(c.author == "alice" && c.repo == "o/r" && c.rollupState == "SUCCESS" && c.headOid == "c0ffee")
    #expect(c.title == "Add audit log export" && c.updatedAt == Date(timeIntervalSince1970: 1796634000))
    #expect(c.body.isEmpty)
    // A PR that the user already approved is no candidate (the search index can lag); a comment by the user is not an approval.
    let approved = theirs.replacingOccurrences(of: #""state": "COMMENTED""#, with: #""state": "APPROVED""#)
    let other = theirs.replacingOccurrences(of: #""login": "me"}, "state": "COMMENTED""#, with: #""login": "bob"}, "state": "APPROVED""#)
    #expect(try GitHubData.parse(response([], search: [approved])).approveCandidates.isEmpty)
    // The user's change request must not get an approval when the search index still returns the PR.
    let rejected = theirs.replacingOccurrences(of: #""state": "COMMENTED""#, with: #""state": "CHANGES_REQUESTED""#)
    #expect(try GitHubData.parse(response([], search: [rejected])).approveCandidates.isEmpty)
    #expect(try GitHubData.parse(response([], search: [other])).approveCandidates.count == 1)
}

@Test func parsesChangedFilesAndSkipsMissingPRs() throws {
    let json = Data(#"""
    {"data": {"nodes": [{"id": "PR_1", "headRefOid": "a1", "changedFiles": 120, "files": {"nodes": [{"path": "db/Migrations/1.sql"}]}}, null]}}
    """#.utf8)
    let files = try GitHubData.parseFiles(json)
    #expect(files.count == 1 && files["PR_1"]?.paths == ["db/Migrations/1.sql"] && files["PR_1"]?.count == 120 && files["PR_1"]?.head == "a1")
    #expect(GitHubData.query(withApprove: true, withBodies: false).contains("id number title url"))
}

@Test func approveSearchAsksBodiesOnlyForSkipKeywords() throws {
    #expect(!GitHubData.query(withApprove: true, withBodies: false).contains("body"))
    #expect(GitHubData.query(withApprove: true, withBodies: false, approveBodies: true).contains("id number title body url"))
    let withBody = theirs.replacingOccurrences(of: #""number": 3,"#, with: #""number": 3, "body": "WIP, do not approve","#)
    let c = try #require(GitHubData.parse(response([], search: [withBody])).approveCandidates.first)
    #expect(c.body == "WIP, do not approve")
}

private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

@Test func cachedBodyServesAnUneditedPR() throws {
    let cache: GitHubData.Bodies = ["PR_1": PRBody(edited: date("2026-12-06T10:00:00Z"), text: "Fixes XYZ-9")]
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z", edited: "2026-12-06T10:00:00Z")]),
                                    bodies: cache)
    #expect(snap.prs.first?.linearKeys == ["ABC-1", "XYZ-9"])
    #expect(snap.missingBodies.isEmpty && snap.bodies == cache)
}

@Test func editedPRBodyIsMissing() throws {
    let cache: GitHubData.Bodies = ["PR_1": PRBody(edited: date("2026-12-06T10:00:00Z"), text: "Fixes XYZ-9")]
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z", edited: "2026-12-07T09:00:00Z")]),
                                    bodies: cache)
    #expect(snap.prs.first?.linearKeys == ["ABC-1"])
    #expect(snap.missingBodies == ["PR_1"] && snap.bodies.isEmpty)
}

@Test func bodyInResponseIsUsedAndOnlyListedPRsAreKept() throws {
    let cache: GitHubData.Bodies = ["PR_1": PRBody(edited: nil, text: "old"), "PR_9": PRBody(edited: nil, text: "Fixes XYZ-9")]
    let snap = try GitHubData.parse(response([mine(1, updated: "2026-12-07T10:00:00Z", body: "Fixes XYZ-7"),
                                              mine(2, updated: "2026-12-07T10:00:00Z", archived: true, body: "x")]),
                                    bodies: cache)
    #expect(snap.prs.first?.linearKeys == ["ABC-1", "XYZ-7"])
    #expect(snap.bodies == ["PR_1": PRBody(edited: nil, text: "Fixes XYZ-7")] && snap.missingBodies.isEmpty)
}

@Test func parsesBodiesAndSkipsGonePRs() throws {
    let json = #"{"data": {"nodes": [{"id": "PR_1", "lastEditedAt": "2026-12-06T10:00:00Z", "body": "b"}, null]}}"#
    #expect(try GitHubData.parseBodies(Data(json.utf8)) == ["PR_1": PRBody(edited: date("2026-12-06T10:00:00Z"), text: "b")])
}

@Test func graphQLErrorsThrow() {
    #expect(throws: GitHubData.QueryError.self) {
        try GitHubData.parse(Data(#"{"data": null, "errors": [{"message": "Bad credentials"}]}"#.utf8))
    }
}

@Test func approveSearchAndQueryShape() {
    var s = ApproveSettings()
    s.owners = ["Acme"]
    s.authors = ["a", "b"]
    let now = date("2027-01-02T23:59:59Z").addingTimeInterval(0.75)
    let search = "is:pr is:open archived:false -reviewed-by:@me org:Acme author:a author:b"
    #expect(GitHubData.approveSearch(s, now: now) == "\(search) created:>=2026-12-30T23:59:59Z")
    #expect(GitHubData.approveSearch(s, now: now.addingTimeInterval(1)) == "\(search) created:>=2026-12-31T00:00:00Z")
    #expect(GitHubData.query(withApprove: true, withBodies: false).contains("search(query: $q"))
    #expect(!GitHubData.query(withApprove: true, withBodies: true).contains("contexts"))
    #expect(!GitHubData.query(withApprove: false, withBodies: false).contains("search("))
    #expect(GitHubData.query(withApprove: false, withBodies: false).contains("states: OPEN"))
    #expect(GitHubData.query(withApprove: false, withBodies: true).contains("body"))
    #expect(!GitHubData.query(withApprove: false, withBodies: false).contains("body"))
}

@Test func rerunTakesOnlyFailedRunsOfTheHeadCommit() throws {
    let json = #"[{"databaseId":1,"conclusion":"failure"},{"databaseId":2,"conclusion":"success"},{"databaseId":3,"conclusion":""},{"databaseId":4,"conclusion":"timed_out"},{"databaseId":5,"conclusion":"cancelled"},{"databaseId":6,"conclusion":"skipped"}]"#
    #expect(try Rerun.failedRuns(Data(json.utf8)) == [1, 4, 5])
}

@Test func filesOfANewerHeadCommitAreLeftOut() {
    func candidate(_ id: String) -> ApproveCandidate {
        ApproveCandidate(id: id, number: 1, url: URL(string: "https://github.com/o/r/pull/1")!, repo: "o/r", author: "alice",
                         isDraft: false, base: "dev", headOid: "a1", rollupState: "SUCCESS")
    }
    var snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [candidate("PR_1"), candidate("PR_2")])
    snap.addFiles(["PR_1": (["a.swift"], 1, "a1"), "PR_2": (["a.swift"], 1, "b2")])
    #expect(snap.approveCandidates.map(\.files) == [["a.swift"], nil])
    // A push after the search: Skip paths does not know the files, so the PR is not approved.
    #expect(ApproveRules.pathBlock(snap.approveCandidates[1], patterns: ["db/"]) == "changed files not known")
}

/// `theirs` as the search `back` returns it, with one opinionated review.
private func back(_ state: String, body: String, login: String = "me", number: Int = 3) -> String {
    theirs.replacing(#""number": 3"#, with: #""number": \#(number)"#).replacing("pull/3", with: "pull/\(number)")
        .replacing(#""latestReviews": {"nodes": [{"author": {"login": "me"}, "state": "COMMENTED"}]}"#,
                   with: #""headRefName": "alice/audit", "latestOpinionatedReviews": {"nodes": [{"author": {"login": "\#(login)"}, "state": "\#(state)", "body": "\#(body)"}]}"#)
}

private func candidates(search: [String] = [], back: [String]) throws -> [ApproveCandidate] {
    let json = """
    {"data": {"viewer": {"login": "me", "avatarUrl": null, "pullRequests": {"nodes": []}},
      "search": {"nodes": [\(search.joined(separator: ","))]}, "back": {"nodes": [\(back.joined(separator: ","))]}}}
    """
    return try GitHubData.parse(Data(json.utf8)).approveCandidates
}

@Test func onlyTheReviewersChangeRequestComesBack() throws {
    let marked = "Two bugs.\\n<!-- previewer -->"
    let pr = try #require(candidates(back: [back("CHANGES_REQUESTED", body: marked)]).first)
    #expect(pr.number == 3 && pr.headOid == "c0ffee" && pr.headRef == "alice/audit")
    #expect(try candidates(back: [back("CHANGES_REQUESTED", body: marked + "\\r\\n  \\n")]).count == 1)
    #expect(try candidates(back: [back("CHANGES_REQUESTED", body: "Two bugs.")]).isEmpty)
    // The user quotes the marker in a review of their own.
    #expect(try candidates(back: [back("CHANGES_REQUESTED", body: marked + "\\nI disagree.")]).isEmpty)
    #expect(try candidates(back: [back("CHANGES_REQUESTED", body: "Why is <!-- previewer -->")]).isEmpty)
    #expect(try candidates(back: [back("APPROVED", body: marked)]).isEmpty)
    #expect(try candidates(back: [back("DISMISSED", body: marked)]).isEmpty)
    #expect(try candidates(back: [back("CHANGES_REQUESTED", body: marked, login: "bob")]).isEmpty)
    // A user who only commented has no opinionated review.
    #expect(try candidates(back: [theirs]).isEmpty)
}

@Test func aNewReviewRequestOrALaterCommentStillComesBack() throws {
    let hit = back("CHANGES_REQUESTED", body: "<!-- previewer -->")
    // `latestReviews` is empty after a new request, and has the comment after a comment.
    for reviews in ["", #"{"author": {"login": "me"}, "state": "COMMENTED"}"#] {
        let pr = hit.replacing(#""headRefName""#, with: #""latestReviews": {"nodes": [\#(reviews)]}, "headRefName""#)
        #expect(try candidates(back: [pr]).count == 1)
    }
}

@Test func aPRInBothSearchesCountsOnce() throws {
    let marked = back("CHANGES_REQUESTED", body: "<!-- previewer -->")
    let other = back("CHANGES_REQUESTED", body: "<!-- previewer -->", number: 4)
    #expect(try candidates(search: [theirs], back: [marked, other]).map(\.number) == [3, 4])
}

@Test func withNoReviewerTheSearchIsAsBefore() {
    var s = ApproveSettings()
    s.authors = ["alice"]
    let now = date("2027-01-02T23:59:59Z")
    #expect(GitHubData.searchFields(s, now: now) == ["q=is:pr is:open archived:false -reviewed-by:@me author:alice created:>=2026-12-30T23:59:59Z"])
    let query = GitHubData.query(withApprove: true, withBodies: false)
    #expect(query.hasPrefix("query($q: String!) {\n  viewer {"))
    #expect(query.hasSuffix("""
          }
        }
      }
      search(query: $q, type: ISSUE, first: 100) {
        nodes { ... on PullRequest {
          id number title url isDraft baseRefName headRefOid updatedAt author { login }
          repository { nameWithOwner }
          latestReviews(first: 100) { nodes { author { login } state } }
          commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        } }
      }
    }
    """))
    s.reviewer = "bot:Checker"
    #expect(GitHubData.searchFields(s, now: now) == [
        "q=is:pr is:open archived:false -reviewed-by:@me author:alice created:>=2026-12-30T23:59:59Z",
        "back=is:pr is:open archived:false reviewed-by:@me review:changes_requested author:alice created:>=2026-12-30T23:59:59Z",
    ])
    let both = GitHubData.query(withApprove: true, withBodies: false, withBack: true)
    #expect(both.hasPrefix("query($q: String!, $back: String!) {"))
    #expect(both.contains("  search(query: $q, type: ISSUE, first: 100) {") && both.contains("  back: search(query: $back, type: ISSUE, first: 100) {"))
    #expect(both.contains("latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }"))
    #expect(both.components(separatedBy: "baseRefName headRefName headRefOid updatedAt author").count == 3)
}
