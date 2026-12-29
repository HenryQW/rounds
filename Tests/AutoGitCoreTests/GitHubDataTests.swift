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
    #expect(notices == [reasons])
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

private func requestSettings(authors: [String] = ["alice"]) -> ApproveSettings {
    var s = ApproveSettings()
    s.owners = ["acme"]
    s.authors = authors
    s.reviewer = "bot:Checker"
    s.requestAuthors = ["bob", "carol"]
    return s
}

/// A list for review requests changes nothing until it has an entry: the literal text of the query before D72.
@Test func withNoAuthorsOnRequestTheCallIsAsBefore() {
    var s = requestSettings()
    s.requestAuthors = []
    let now = date("2027-01-02T23:59:59Z")
    #expect(GitHubData.searchFields(s, now: now) == [
        "q=is:pr is:open archived:false -reviewed-by:@me org:acme author:alice created:>=2026-12-30T23:59:59Z",
        "back=is:pr is:open archived:false reviewed-by:@me review:changes_requested org:acme author:alice created:>=2026-12-30T23:59:59Z",
    ])
    #expect(GitHubData.query(s, withBodies: false) == """
    query($q: String!, $back: String!) {
      viewer {
        login avatarUrl
        pullRequests(states: OPEN, first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) {
          nodes {
            id lastEditedAt
            number title url isDraft baseRefName headRefName headRefOid updatedAt reviewDecision mergeStateStatus
            repository { nameWithOwner isArchived viewerDefaultMergeMethod }
            labels(first: 20) { nodes { name } }
            reviewThreads(first: 100) { totalCount nodes { isResolved isOutdated } }
            latestReviews(first: 100) { nodes { state author { login } } }
            commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
          }
        }
      }
      search(query: $q, type: ISSUE, first: 100) {
        nodes { ... on PullRequest {
          id number title url isDraft baseRefName headRefName headRefOid updatedAt author { login }
          repository { nameWithOwner }
          latestReviews(first: 100) { nodes { author { login } state } }
          commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        } }
      }
      back: search(query: $back, type: ISSUE, first: 100) {
        nodes { ... on PullRequest {
          id number title url isDraft baseRefName headRefName headRefOid updatedAt author { login }
          repository { nameWithOwner }
          latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }
          commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        } }
      }
    }
    """)
    // With no reviewer the list has no effect.
    s.requestAuthors = ["bob"]
    s.reviewer = ""
    #expect(GitHubData.searchFields(s, now: now) == ["q=is:pr is:open archived:false -reviewed-by:@me org:acme author:alice created:>=2026-12-30T23:59:59Z"])
    #expect(GitHubData.query(s, withBodies: false).hasPrefix("query($q: String!) {") && !GitHubData.query(s, withBodies: false).contains("asks"))
    #expect(GitHubData.query(nil, withBodies: false).hasPrefix("query {") && !GitHubData.query(nil, withBodies: false).contains("search("))
}

@Test func theSearchForRequestsNamesTheUserAndTheSecondList() {
    let now = date("2027-01-02T23:59:59Z")
    let asks = "asks=is:pr is:open archived:false user-review-requested:@me org:acme author:bob author:carol created:>=2026-12-30T23:59:59Z"
    let fields = GitHubData.searchFields(requestSettings(), now: now)
    #expect(fields.count == 3 && fields.last == asks)
    let query = GitHubData.query(requestSettings(), withBodies: false)
    #expect(query.hasPrefix("query($q: String!, $back: String!, $asks: String!) {") && query.contains("  asks: search(query: $asks,"))
    #expect(query.contains("""
        reviewDecision viewerLatestReview { submittedAt } pending: reviews(states: PENDING, first: 1) { totalCount }
              reviewRequests(first: 100) { nodes { requestedReviewer { ... on User { login } } } }
              latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }
              timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 100) { nodes { ... on ReviewRequestedEvent {
                createdAt requestedReviewer { ... on User { login } }
              } } }
        """))
    // With no author, `q` and `back` would find every PR, so they are in neither the variables nor the query.
    #expect(GitHubData.searchFields(requestSettings(authors: []), now: now) == [asks])
    let alone = GitHubData.query(requestSettings(authors: []), withBodies: false)
    #expect(alone.hasPrefix("query($asks: String!) {") && alone.contains("  asks: search(query: $asks,") && alone.contains("headRefName"))
    #expect(!alone.contains("$q") && !alone.contains("$back") && alone.components(separatedBy: "search(").count == 2)
}

private let requestTime = "2026-12-30T09:15:42Z"

private func asking(open: [String] = ["me"], requests: [(String, String)] = [("me", requestTime)], review: String? = nil,
                    opinion: (state: String, body: String)? = nil, by: String = "me", decision: String? = "REVIEW_REQUIRED",
                    pending: Int = 0) -> String {
    // An empty login is a team.
    func reviewer(_ login: String) -> String { #""requestedReviewer": \#(login.isEmpty ? "{}" : #"{"login": "\#(login)"}"#)"# }
    let events = requests.map { #"{"createdAt": "\#($0.1)", \#(reviewer($0.0))}"# }
    let opinions = opinion.map { #"{"author": {"login": "\#(by)"}, "state": "\#($0.state)", "body": "\#($0.body)"}"# } ?? ""
    return theirs.replacing(#""latestReviews": {"nodes": [{"author": {"login": "me"}, "state": "COMMENTED"}]}"#, with: """
        "headRefName": "alice/audit", "reviewDecision": \(decision.map { "\"\($0)\"" } ?? "null"), "pending": {"totalCount": \(pending)},
        "viewerLatestReview": \(review.map { "{\"submittedAt\": \"\($0)\"}" } ?? "null"),
        "reviewRequests": {"nodes": [\(open.map { "{\(reviewer($0))}" }.joined(separator: ","))]},
        "latestOpinionatedReviews": {"nodes": [\(opinions)]}, "timelineItems": {"nodes": [\(events.joined(separator: ","))]}
        """)
}

private func requested(_ hit: String, search: [String] = []) throws -> [ApproveCandidate] {
    let q = search.isEmpty ? "" : #""search": {"nodes": [\#(search.joined(separator: ","))]}, "#
    return try GitHubData.parse(Data("""
    {"data": {"viewer": {"login": "Me", "avatarUrl": null, "pullRequests": {"nodes": []}}, \(q)"asks": {"nodes": [\(hit), {}]}}}
    """.utf8)).approveCandidates
}

@Test func anOpenRequestToTheUserIsACandidateWithItsTime() throws {
    let pr = try #require(requested(asking(requests: [("me", "2026-12-29T08:00:00Z"), ("ME", requestTime), ("bob", "2026-12-30T10:00:00Z"), ("", "2026-12-30T11:00:00Z")])).first)
    #expect(!pr.byAuthors && pr.request == ReviewRequest(at: date(requestTime)) && pr.headRef == "alice/audit")
    // Not in the last 100 requests: the time is not known.
    #expect(try requested(asking(requests: [("bob", requestTime)])).first?.request == ReviewRequest(at: nil))
    // A request to a team, and one that the author took back.
    #expect(try requested(asking(open: ["", "bob"])).isEmpty && requested(asking(open: [])).isEmpty)
    // A team that is asked later does not hide the request to the user.
    let both = asking(open: ["me", ""], requests: [("me", requestTime), ("", "2026-12-30T11:00:00Z")])
    #expect(try requested(both).first?.request == ReviewRequest(at: date(requestTime)))
}

@Test func aReviewAfterTheRequestAnswersIt() throws {
    #expect(try requested(asking(review: "2026-12-30T09:15:43Z")).isEmpty)
    #expect(try requested(asking(review: requestTime)).isEmpty)
    #expect(try requested(asking(review: "2026-12-30T09:15:41Z")).first?.request == ReviewRequest(at: date(requestTime), reviewedBefore: true))
}

@Test func theReplyTellsWhatStopsARequest() throws {
    func stop(_ opinion: (state: String, body: String)? = nil, decision: String? = "REVIEW_REQUIRED", pending: Int = 0,
              review: String? = "2026-12-30T08:00:00Z") throws -> String? {
        ApproveRules.stop(try #require(requested(asking(review: review, opinion: opinion, decision: decision, pending: pending)).first?.request))
    }
    // `viewerLatestReview` can be a later comment: the approval still stands.
    #expect(try stop(("APPROVED", "")) == "you approved it already")
    #expect(try stop(("DISMISSED", "")) == nil)
    #expect(try stop(decision: "APPROVED") == "has enough approvals")
    #expect(try stop(decision: nil) == nil && stop() == nil)
    #expect(try stop(("CHANGES_REQUESTED", "Two bugs.")) == "you asked for changes")
    #expect(try stop(("CHANGES_REQUESTED", "Two bugs.\\n<!-- previewer -->")) == nil)
    #expect(try stop(pending: 1) == "you have a review in progress")
    // The review of another person is not the user's.
    for state in ["APPROVED", "CHANGES_REQUESTED"] {
        let other = asking(opinion: (state, ""), by: "bob")
        #expect(try requested(other).first?.request == ReviewRequest(at: date(requestTime)))
    }
}

@Test func aPRInTheAuthorsAndTheRequestsCountsOnceAsOneOfTheAuthors() throws {
    let other = theirs.replacing(#""number": 3"#, with: #""number": 4"#).replacing("pull/3", with: "pull/4")
    let prs = try requested(asking(), search: [theirs, other])
    #expect(prs.map(\.number) == [3, 4] && prs.map(\.byAuthors) == [true, true])
    #expect(prs.map { $0.request?.at } == [date(requestTime), nil])
    // An answered request takes nothing from the search of the authors.
    #expect(try requested(asking(review: "2026-12-30T10:00:00Z"), search: [theirs]).map(\.request) == [nil])
}
