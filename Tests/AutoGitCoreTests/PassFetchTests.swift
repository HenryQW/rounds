import Foundation
import Testing
@testable import AutoGitCore

/// The user's open PRs on GitHub. A cursor is the sort time and the number of the last PR of a page, as GitHub's is
/// (`cursor:v2:` with a time and an id), so it does not move when a PR leaves the list. Calls count from 1.
private final class FakeGitHub {
    struct PR {
        var number: Int, created: Int, updated: Int
        var head = "a", draft = false, body = ""
    }

    var open: [PR]
    var hits: [[String: Any]] = []
    var login = "me"
    var beforeCall: (Int, FakeGitHub) -> Void = { _, _ in }
    var replyOverride: (Int) -> String? = { _ in nil }
    private(set) var calls: [(query: String, fields: [String])] = []

    init(_ count: Int) { open = (1...count).map { PR(number: $0, created: $0, updated: $0) } }

    static let tooLarge = #"{"message": "Resource limits for this query exceeded."}"#
    static func url(_ n: Int) -> String { "https://github.com/o/r/pull/\(n)" }

    func ask(_ query: String, _ fields: [String]) throws -> Data {
        calls.append((query, fields))
        beforeCall(calls.count, self)
        if let text = replyOverride(calls.count) { return Data(text.utf8) }
        if query == GitHubData.bodyQuery {
            let ids = fields.map { $0.replacing("ids[]=PR_", with: "") }
            guard ids.count <= 100 else { throw GitHubData.QueryError(errorDescription: "more than 100 ids") }
            return try json(["nodes": ids.map { id in ["id": "PR_\(id)", "body": "Fixes XYZ-\(id)"] }])
        }
        for variable in query.matches(of: /\$(\w+): String!/) where !fields.contains(where: { $0.hasPrefix("\(variable.1)=") }) {
            throw GitHubData.QueryError(errorDescription: "Variable $\(variable.1) of type String! was provided invalid value")
        }
        var viewer: [String: Any] = ["login": login], data: [String: Any] = [:]
        let own = query.firstMatch(of: /pullRequests\(states: OPEN, first: (\d+).*field: (\w+)/)
        if let own {
            let byTime = own.2 == "CREATED_AT" ? \PR.created : \PR.updated
            let key = { (pr: PR) in (pr[keyPath: byTime], pr.number) }
            let after = fields.first { $0.hasPrefix("after=") }?.dropFirst(6).split(separator: " ").compactMap { Int($0) }
            let rest = open.sorted { key($0) > key($1) }.filter { pr in after.map { key(pr) < ($0[0], $0[1]) } ?? true }
            let page = rest.prefix(Int(own.1)!)
            viewer["pullRequests"] = [
                "pageInfo": ["hasNextPage": rest.count > page.count, "endCursor": page.last.map { "\(key($0).0) \($0.number)" } as Any],
                "nodes": page.map { node($0, body: query.contains(" body")) },
            ]
        }
        data["viewer"] = viewer
        if query.contains("search(") { data["search"] = ["nodes": hits] }
        // Measured on 2027-01-01 (D89): GitHub refuses 95 own PRs with the searches, and 95 alone take 8 of its 10 s.
        let isTooLarge = own.map { Int($0.1)! > 50 || query.contains("search(") } ?? false
        return try json(data, errors: isTooLarge ? [["message": "Resource limits for this query exceeded."]] : nil)
    }

    private func json(_ data: [String: Any], errors: [[String: String]]? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": data].merging(errors.map { ["errors": $0] } ?? [:]) { $1 })
    }

    private func node(_ pr: PR, body: Bool) -> [String: Any] {
        let time = Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + pr.updated)).formatted(.iso8601)
        let out: [String: Any] = [
            "id": "PR_\(pr.number)", "number": pr.number, "title": "PR \(pr.number)", "url": Self.url(pr.number), "isDraft": pr.draft,
            "baseRefName": "dev", "headRefName": "fix", "headRefOid": pr.head, "updatedAt": time,
            "reviewDecision": "APPROVED", "mergeStateStatus": "CLEAN",
            "repository": ["nameWithOwner": "o/r", "isArchived": false, "viewerDefaultMergeMethod": "SQUASH"],
            "labels": ["nodes": []], "reviewThreads": ["totalCount": 0, "nodes": []],
            "latestReviews": ["nodes": [["state": "APPROVED", "author": ["login": "bob"]]]],
            "commits": ["nodes": [["commit": ["statusCheckRollup": ["state": "SUCCESS"]]]]],
        ]
        return body ? out.merging(["body": pr.body]) { $1 } : out
    }

    static func hit(_ n: Int, by author: String, head: String = "a") -> [String: Any] {
        ["id": "PR_\(n)", "number": n, "title": "PR \(n)", "url": url(n), "isDraft": false, "baseRefName": "dev", "headRefName": "fix",
         "headRefOid": head, "updatedAt": "2027-01-01T00:00:00Z", "author": ["login": author], "repository": ["nameWithOwner": "o/r"],
         "latestReviews": ["nodes": []], "commits": ["nodes": [["commit": ["statusCheckRollup": ["state": "SUCCESS"]]]]]]
    }

    func snapshot(approve: ApproveSettings? = authors, bodies: GitHubData.Bodies = ["other": PRBody(edited: nil, text: "")]) async throws -> GitHubData.Snapshot {
        try await GitHubData.fetch(approve: approve, teamKeys: ["XYZ"], bodies: bodies) { try self.ask($0, $1) }
    }

    static var authors: ApproveSettings {
        var s = ApproveSettings()
        (s.enabled, s.authors) = (true, ["alice"])
        return s
    }
}

/// With a search: 1 is the searches, 2 the first page.
private let secondPageCall = 3

private func numbers(_ s: GitHubData.Snapshot) -> [Int] { s.prs.map(\.number).sorted() }

@Test func aPassReadsEachOpenPROfALongList() async throws {
    let github = FakeGitHub(120)
    github.hits = [FakeGitHub.hit(900, by: "alice")]
    let snap = try await github.snapshot()
    #expect(numbers(snap) == Array(1...120) && snap.approveCandidates.map(\.number) == [900])
    #expect(snap.prs.first?.number == 120)
}

@Test func aRefreshAsksNoSearch() async throws {
    let github = FakeGitHub(3)
    #expect(try await numbers(github.snapshot(approve: nil)) == [1, 2, 3])
    #expect(!github.calls.contains { $0.query.contains("search(") || $0.fields.contains { $0.hasPrefix("q=") } })
}

/// Pages: 120...71, 70...21, 20...1.
@Test func aPRThatChangesBetweenTwoPagesIsNeverLostOrReadTwice() async throws {
    let github = FakeGitHub(120)
    github.beforeCall = { call, github in
        guard call == secondPageCall else { return }
        github.open.removeAll { [115, 60].contains($0.number) }
        github.open.append(.init(number: 121, created: 121, updated: 121))
        for i in github.open.indices where github.open[i].number == 30 { github.open[i].updated = 500 }
    }
    let snap = try await github.snapshot()
    // 115 closed after its page was read. 121 is for the next pass.
    #expect(numbers(snap) == (1...120).filter { $0 != 60 })
    #expect(snap.prs.first?.number == 30)
}

@Test func aPROnTwoPagesCountsOnceWithItsLaterState() async throws {
    let github = FakeGitHub(60)
    github.beforeCall = { call, github in
        guard call == secondPageCall else { return }
        // `created: 0` puts PR 60 on the second page too.
        github.open = github.open.filter { $0.number <= 10 } + [.init(number: 60, created: 0, updated: 99, draft: true)]
    }
    let snap = try await github.snapshot()
    #expect(numbers(snap) == Array(1...60))
    #expect(snap.prs.first { $0.number == 60 }?.isDraft == true)
}

/// The calls of this fetch: the searches, 3 pages, 2 groups of bodies.
@Test(arguments: 1...6, [true, false])
func aFailedCallLeavesNoSnapshot(_ failed: Int, thrown: Bool) async throws {
    struct Failure: Error {}
    let github = FakeGitHub(120)
    // The data of a reply with an error is not complete, as the one for the resource limit.
    github.replyOverride = { $0 == failed && !thrown ? #"{"data": {"viewer": {"login": "me", "avatarUrl": null, "pullRequests": {"pageInfo": {"hasNextPage": false, "endCursor": null}, "nodes": []}}, "nodes": []}, "errors": [\#(FakeGitHub.tooLarge)]}"# : nil }
    await #expect(throws: (any Error).self) {
        try await GitHubData.fetch(approve: FakeGitHub.authors, bodies: ["other": PRBody(edited: nil, text: "")]) {
            if thrown, github.calls.count + 1 == failed { throw Failure() }
            return try github.ask($0, $1)
        }
    }
    #expect(github.calls.count == (thrown ? failed - 1 : failed))
}

@Test(arguments: [#""same""#, "null", nil])
func aListThatDoesNotEndIsAnError(_ cursor: String?) async throws {
    let github = FakeGitHub(1)
    github.replyOverride = { call in
        let next = cursor ?? "\"\(call)\""
        return #"{"data": {"viewer": {"login": "me", "avatarUrl": null, "pullRequests": {"pageInfo": {"hasNextPage": true, "endCursor": \#(next)}, "nodes": []}}}}"#
    }
    await #expect(throws: GitHubData.QueryError.self) { try await github.snapshot(approve: nil) }
    #expect(github.calls.count == (cursor == nil ? GitHubData.maxPages : cursor == "null" ? 1 : 2))
}

@Test func aPageWithNoPageInfoOrWithANullPRIsAnError() async throws {
    func read(_ page: String) async throws -> GitHubData.Snapshot {
        let github = FakeGitHub(1)
        github.replyOverride = { _ in #"{"data": {"viewer": {"login": "me", "avatarUrl": null, "pullRequests": {\#(page)}}}}"# }
        return try await github.snapshot(approve: nil)
    }
    let lastPage = #""pageInfo": {"hasNextPage": false, "endCursor": null}"#
    #expect(try await read(#"\#(lastPage), "nodes": []"#).prs.isEmpty)
    await #expect(throws: DecodingError.self) { try await read(#""nodes": []"#) }
    await #expect(throws: DecodingError.self) { try await read(#"\#(lastPage), "nodes": [null]"#) }
}

@Test func theSearchCallHasAFieldForEachSearch() async throws {
    let github = FakeGitHub(1)
    var s = FakeGitHub.authors
    (s.reviewer, s.requestAuthors) = ("bot:Checker", ["bob"])
    _ = try await github.snapshot(approve: s)
    #expect(github.calls.first?.fields.map { $0.prefix { $0 != "=" } } == ["q", "back", "asks"])
}

@Test(arguments: [2, 3])
func anotherAccountInTheMiddleOfAFetchIsAnError(_ call: Int) async throws {
    let github = FakeGitHub(60)
    github.beforeCall = { if $0 == call { $1.login = "other" } }
    await #expect(throws: GitHubData.QueryError.self) { try await github.snapshot() }
}

@Test func theBodiesOfALongListComeInGroups() async throws {
    let github = FakeGitHub(120)
    let snap = try await github.snapshot()
    #expect(github.calls.filter { $0.query == GitHubData.bodyQuery }.map(\.fields.count) == [100, 20])
    #expect(snap.missingBodies.isEmpty && snap.prs.allSatisfy { $0.linearKeys == ["XYZ-\($0.number)"] })
    #expect(try await github.snapshot(bodies: [:]).bodies.count == 120 && github.calls.filter { $0.query == GitHubData.bodyQuery }.count == 2)
}

@Test func cachedBodiesStayWhenAnotherPRIsNewOrEdited() async throws {
    let github = FakeGitHub(3)
    // PR 1 is not edited since, PR 2 is edited, PR 3 is new. The fake gives PR n the body "Fixes XYZ-n".
    let snap = try await github.snapshot(approve: nil, bodies: [
        "PR_1": PRBody(edited: nil, text: "Fixes XYZ-71"), "PR_2": PRBody(edited: .distantPast, text: "Fixes XYZ-72"),
    ])
    #expect(github.calls.last?.fields.sorted() == ["ids[]=PR_2", "ids[]=PR_3"])
    #expect(snap.prs.sorted { $0.number < $1.number }.map(\.linearKeys) == [["XYZ-71"], ["XYZ-2"], ["XYZ-3"]])
    #expect(snap.missingBodies.isEmpty && snap.bodies.count == 3)
}

@Test func anOwnPRThatIsAlsoASearchHitMergesOnItsPageAlone() async throws {
    let github = FakeGitHub(1)
    github.hits = [FakeGitHub.hit(1, by: "me", head: "old")]
    github.beforeCall = { if $0 == 2 { $1.open[0].head = "new" } }
    var c = ConfigFields()
    c.approve = FakeGitHub.authors
    c.merge.enabled = true
    let plan = Pass.plan(try await github.snapshot(), config: c)
    #expect(plan.count == 2 && plan.first == .skip(url: URL(string: FakeGitHub.url(1))!, who: "me", reason: "your own PR", title: "PR 1"))
    guard case .merge(let pr, let arguments) = plan.last else { Issue.record("no merge"); return }
    let guarded = try #require(arguments.firstIndex(of: "--match-head-commit"))
    #expect(pr.headOid == "new" && arguments[guarded + 1] == "new")
    github.beforeCall = { if $0 == 4 { $1.open[0].draft = true } }
    #expect(!Pass.plan(try await github.snapshot(), config: c).contains { if case .merge = $0 { true } else { false } })
}
