import Foundation
import Testing
@testable import AutoGitCore

/// The user's open PRs on GitHub, which can change before each call. A cursor is the creation time and the number of the
/// last PR of a page, as GitHub's is (`cursor:v2:` with a time and an id), so it does not move when a PR leaves the list.
private final class FakeGitHub {
    struct PR {
        var number: Int, created: Int, updated: Int
        var head = "a", draft = false, body = ""
    }

    var open: [PR]
    var hits: [[String: Any]] = []
    var login = "me"
    /// Runs before the call with this number, from 1.
    var change: (Int, FakeGitHub) -> Void = { _, _ in }
    /// The reply to the call with this number in place of the true one.
    var reply: (Int) -> String? = { _ in nil }
    private(set) var calls: [(query: String, fields: [String])] = []

    init(_ count: Int) { open = (1...count).map { PR(number: $0, created: $0, updated: $0) } }

    static let tooLarge = #"{"message": "Resource limits for this query exceeded."}"#
    static func url(_ n: Int) -> String { "https://github.com/o/r/pull/\(n)" }

    func ask(_ query: String, _ fields: [String]) throws -> Data {
        calls.append((query, fields))
        change(calls.count, self)
        if let text = reply(calls.count) { return Data(text.utf8) }
        if query == GitHubData.bodyQuery {
            let ids = fields.map { $0.replacing("ids[]=PR_", with: "") }
            guard ids.count <= 100 else { throw GitHubData.QueryError(errorDescription: "more than 100 ids") }
            return try json(["nodes": ids.map { id in ["id": "PR_\(id)", "body": "Fixes XYZ-\(id)"] }])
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
        // Measured on 2027-01-01: 95 own PRs with the searches are over the limit of GitHub, and 95 alone take 8 of the 10 s
        // that a query has. So this GitHub takes 50 own PRs, and no search with them.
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

    /// A PR as the search returns it.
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

private func numbers(_ s: GitHubData.Snapshot) -> [Int] { s.prs.map(\.number).sorted() }

@Test func aPassReadsEachOpenPROfALongList() async throws {
    let github = FakeGitHub(120)
    github.hits = [FakeGitHub.hit(900, by: "alice")]
    let snap = try await github.snapshot()
    #expect(numbers(snap) == Array(1...120) && snap.approveCandidates.map(\.number) == [900])
    // Newest update first, whatever the order of the pages.
    #expect(snap.prs.first?.number == 120)
}

@Test func aRefreshAsksNoSearch() async throws {
    let github = FakeGitHub(3)
    #expect(try await numbers(github.snapshot(approve: nil)) == [1, 2, 3])
    #expect(!github.calls.contains { $0.query.contains("search(") || $0.fields.contains { $0.hasPrefix("q=") } })
}

/// Pages: 120...71, 70...21, 20...1. The change comes after the first page.
@Test func aPRThatChangesBetweenTwoPagesIsNeverLostOrReadTwice() async throws {
    let github = FakeGitHub(120)
    github.change = { call, github in
        guard call == 3 else { return }
        github.open.removeAll { [115, 60].contains($0.number) }
        github.open.append(.init(number: 121, created: 121, updated: 121))
        // An update moves a PR to the top of a list by update time, before the cursor.
        for i in github.open.indices where github.open[i].number == 30 { github.open[i].updated = 500 }
    }
    let snap = try await github.snapshot()
    // 115 closed after it was read, as after any fetch. 121 is for the next pass.
    #expect(numbers(snap) == (1...120).filter { $0 != 60 })
    #expect(snap.prs.first?.number == 30)
}
