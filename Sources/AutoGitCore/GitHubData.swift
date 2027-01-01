import Foundation

/// One of the user's own open PRs.
public struct PullRequest: Identifiable, Equatable, Sendable {
    public var id: URL { url }
    public var repo: String
    public var number: Int
    public var title: String
    public var url: URL
    public var base: String
    public var isDraft: Bool
    public var updatedAt: Date
    /// APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED, or nil when the repo needs no review.
    public var reviewDecision: String?
    /// Distinct reviewers whose latest review is an approval.
    public var approvals: Int
    /// GitHub's check rollup state; nil when the head commit has no checks.
    public var rollupState: String?
    public var linearKeys: [String]
    public var headOid: String
    /// CLEAN when every branch protection rule holds, the branch is not behind, and there is no conflict.
    public var mergeStateStatus: String
    public var unresolvedThreads: Int
    public var labels: [String]
    /// MERGE, SQUASH or REBASE: the repo's default merge method for the user.
    public var defaultMergeMethod: String
    /// The head branch, the author's login and the logins whose latest review is an approval, for the event payload.
    /// The store does not keep them, so a PR read from the store has empty values.
    public var headRef: String
    public var author: String
    public var approvers: [String]

    public var ci: CIState { CIState(rollup: rollupState) }

    public init(repo: String, number: Int, title: String, url: URL, base: String, isDraft: Bool, updatedAt: Date,
                reviewDecision: String?, approvals: Int, rollupState: String?, linearKeys: [String], headOid: String,
                mergeStateStatus: String, unresolvedThreads: Int, labels: [String], defaultMergeMethod: String,
                headRef: String = "", author: String = "", approvers: [String] = []) {
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.base = base
        self.isDraft = isDraft
        self.updatedAt = updatedAt
        self.reviewDecision = reviewDecision
        self.approvals = approvals
        self.rollupState = rollupState
        self.linearKeys = linearKeys
        self.headOid = headOid
        self.mergeStateStatus = mergeStateStatus
        self.unresolvedThreads = unresolvedThreads
        self.labels = labels
        self.defaultMergeMethod = defaultMergeMethod
        self.headRef = headRef
        self.author = author
        self.approvers = approvers
    }
}

/// A PR body, cached between fetches (D19).
public struct PRBody: Equatable, Sendable {
    /// GitHub's `lastEditedAt`; nil when the PR was never edited.
    public let edited: Date?
    public let text: String

    public init(edited: Date?, text: String) {
        self.edited = edited
        self.text = text
    }
}

/// The GraphQL calls that feed My PRs, the merge function and, when asked, the approve function (GH-4).
public enum GitHubData {
    /// PR bodies by PR node id.
    public typealias Bodies = [String: PRBody]

    /// The search for teammates' PRs: open, not archived, in the owners' orgs, by any of the authors, and not yet
    /// reviewed by the user, so GitHub does not send the PRs that the user already approved (most of them, D45).
    /// Only PRs created in the last 72 hours (GH-8).
    public static func approveSearch(_ s: ApproveSettings, now: Date = .now) -> String {
        search("-reviewed-by:@me", authors: s.authors, s, now: now)
    }

    private static func search(_ review: String, authors: [String], _ s: ApproveSettings, now: Date) -> String {
        let cutoff = Pass.stamp(now.addingTimeInterval(-72 * 60 * 60))
        return (["is:pr", "is:open", "archived:false", review]
            + s.owners.map { "org:\($0)" } + authors.map { "author:\($0)" } + ["created:>=\(cutoff)"])
            .joined(separator: " ")
    }

    /// The last line of each change request of the reviewer. Its reviews have the user's login, so only this tells them
    /// from a review that the user wrote.
    static let reviewerMarker = "<!-- previewer -->"

    /// Only as the last line: the user can quote the marker in a review of their own.
    static func endsWithMarker(_ body: String) -> Bool {
        body.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).last.map(String.init) == reviewerMarker
    }

    /// The fields of `searchQuery`. With a reviewer, `back` finds the PRs with a change request that
    /// the user reviewed, so a PR comes back to the reviewer after a new commit, and `asks` finds the PRs of
    /// `requestAuthors` that ask the user by name (a request to a team does not count). With no authors, `q` and `back`
    /// are left out: without an `author:` they find every PR.
    public static func searchFields(_ s: ApproveSettings, now: Date = .now) -> [String] {
        (s.authors.isEmpty ? [] : ["q=" + approveSearch(s, now: now)])
            + (s.authors.isEmpty || s.reviewer.isEmpty ? []
                : ["back=" + search("reviewed-by:@me review:changes_requested", authors: s.authors, s, now: now)])
            + (s.readsRequests ? ["asks=" + search("user-review-requested:@me", authors: s.requestAuthors, s, now: now)] : [])
    }

    /// The most pages of own PRs that a fetch reads (GH-4).
    static let maxPages = 20

    /// `gh api graphql -f query=<this> [-f after=<cursor>]`: one page of the user's open PRs, without the searches, because
    /// GitHub stops a query at its resource limit (D89). By creation time: a list by update time loses a PR that changes
    /// between two pages. Bodies are most of the bytes, so they come only `withBodies` (D19).
    static func ownQuery(withBodies: Bool) -> String {
        """
        query($after: String) {
          viewer {
            login avatarUrl
            pullRequests(states: OPEN, first: 50, after: $after, orderBy: {field: CREATED_AT, direction: DESC}) {
              pageInfo { hasNextPage endCursor }
              nodes {
                id lastEditedAt\(withBodies ? " body" : "")
                number title url isDraft baseRefName headRefName headRefOid updatedAt reviewDecision mergeStateStatus
                repository { nameWithOwner isArchived viewerDefaultMergeMethod }
                labels(first: 20) { nodes { name } }
                reviewThreads(first: 100) { totalCount nodes { isResolved isOutdated } }
                latestReviews(first: 100) { nodes { state author { login } } }
                commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
              }
            }
          }
        }
        """
    }

    /// `gh api graphql -f query=<this> -f <searchFields>`: the searches of Auto Review. The bodies come only for skip
    /// keywords (D39). `back` (D64) reads the opinionated reviews: `latestReviews` drops the user's change request when a
    /// review is requested again, and shows a later comment in its place. In `asks` (D72), `pending` counts only the user's
    /// own reviews, because GitHub shows no other pending review.
    /// shortcut: first 100 PRs of each search; page through if a search grows past that.
    static func searchQuery(_ s: ApproveSettings) -> String {
        func search(_ name: String, _ reviews: String) -> String {
            """
              \(name) {
                nodes { ... on PullRequest {
                  id number title\(s.skipKeywords.isEmpty ? "" : " body") url isDraft baseRefName\(s.reviewer.isEmpty ? "" : " headRefName") headRefOid updatedAt author { login }
                  repository { nameWithOwner }
                  \(reviews)
                  commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
                } }
              }
            """
        }
        var searches: [(variable: String, text: String)] = []
        if !s.authors.isEmpty {
            searches.append(("$q", search("search(query: $q, type: ISSUE, first: 100)", "latestReviews(first: 100) { nodes { author { login } state } }")))
            if !s.reviewer.isEmpty {
                searches.append(("$back", search("back: search(query: $back, type: ISSUE, first: 100)",
                                                 "latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }")))
            }
        }
        if s.readsRequests {
            searches.append(("$asks", search("asks: search(query: $asks, type: ISSUE, first: 100)", """
                reviewDecision viewerLatestReview { submittedAt } pending: reviews(states: PENDING, first: 1) { totalCount }
                      reviewRequests(first: 100) { nodes { requestedReviewer { ... on User { login } } } }
                      latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }
                      timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 100) { nodes { ... on ReviewRequestedEvent {
                        createdAt requestedReviewer { ... on User { login } }
                      } } }
                """)))
        }
        return """
        query(\(searches.map { $0.variable + ": String!" }.joined(separator: ", "))) {
          viewer { login }
        \(searches.map(\.text).joined(separator: "\n"))
        }
        """
    }

    /// `gh api graphql -f query=<this> -f ids[]=<id> ...`: the bodies of the PRs in `Snapshot.missingBodies`.
    public static let bodyQuery = "query($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequest { id lastEditedAt body } } }"

    /// `gh api graphql -f query=<this> -f ids[]=<id> ...`: the changed files of the approve candidates that pass every
    /// other rule, only with Skip paths (D40). The head commit shows whether the files are of
    /// the commit that the search checked.
    public static let filesQuery = """
        query($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequest {
          id headRefOid changedFiles files(first: 100) { nodes { path } } } } }
        """

    /// The fields of each call for `ids`: GitHub takes 100 node ids a call at most.
    public static func idFields(_ ids: [String]) -> [[String]] {
        stride(from: 0, to: ids.count, by: 100).map { ids[$0..<min($0 + 100, ids.count)].map { "ids[]=\($0)" } }
    }

    /// The changed files of one PR: the listed paths, the count, and the head commit that they are of.
    public typealias Files = (paths: [String], count: Int, head: String)

    /// Parses the reply to `filesQuery`, by node id.
    public static func parseFiles(_ json: Data) throws -> [String: Files] {
        let d: Response.Nodes<Response.Files?> = try payload(json)
        return Dictionary(d.nodes.compactMap { $0.map { ($0.id, ($0.files.nodes.map(\.path), $0.changedFiles, $0.headRefOid)) } },
                          uniquingKeysWith: { $1 })
    }

    /// Reads the snapshot of a pass, or of a refresh with no search (`approve` nil), and the PR bodies that `bodies` lacks
    /// (GH-4). `ask(query, fields)` runs one call and returns the reply. An error of a call or in a reply stops the fetch, so
    /// a partial list is never a snapshot. The user's PRs come last: a merge cannot be undone, so its data is the newest.
    public static func fetch(approve: ApproveSettings?, teamKeys: [String] = [], bodies: Bodies = [:],
                             ask: (_ query: String, _ fields: [String]) async throws -> Data) async throws -> Snapshot {
        var searches: Response.Searches?
        if let approve { searches = try payload(try await ask(searchQuery(approve), searchFields(approve))) }
        var pages: [Response.Viewer] = [], after: String?
        repeat {
            let reply: Response.Own = try payload(try await ask(ownQuery(withBodies: bodies.isEmpty), after.map { ["after=\($0)"] } ?? []))
            pages.append(reply.viewer)
            let info = reply.viewer.pullRequests.pageInfo
            guard info.hasNextPage else { break }
            guard let next = info.endCursor, next != after, pages.count < maxPages else {
                throw QueryError(errorDescription: "GitHub did not end the list of your open PRs after \(pages.count) pages.")
            }
            after = next
        } while true
        let snap = try snapshot(pages, searches, teamKeys: teamKeys, bodies: bodies)
        guard !snap.missingBodies.isEmpty else { return snap }
        var all = bodies
        for fields in idFields(snap.missingBodies) { all.merge(try parseBodies(try await ask(bodyQuery, fields))) { $1 } }
        return try snapshot(pages, searches, teamKeys: teamKeys, bodies: all)
    }

    public struct Snapshot: Equatable, Sendable {
        public let user: GitHubUser
        public let prs: [PullRequest]
        public var approveCandidates: [ApproveCandidate]
        /// The bodies of the listed PRs, the cache for the next fetch.
        public let bodies: Bodies
        /// Node ids of the listed PRs with no body; their Linear keys come from the title and branch only.
        public let missingBodies: [String]

        public init(user: GitHubUser, prs: [PullRequest], approveCandidates: [ApproveCandidate], bodies: Bodies = [:],
                    missingBodies: [String] = []) {
            self.user = user
            self.prs = prs
            self.approveCandidates = approveCandidates
            self.bodies = bodies
            self.missingBodies = missingBodies
        }

        /// Adds the changed files of the approve candidates. Files of another head commit (a push after the search) are
        /// left out, so Skip paths fails closed on that PR (GH-6).
        public mutating func addFiles(_ files: [String: Files]) {
            for i in approveCandidates.indices {
                guard let hit = files[approveCandidates[i].id], hit.head == approveCandidates[i].headOid else { continue }
                approveCandidates[i].files = hit.paths
                approveCandidates[i].changedFiles = hit.count
            }
        }
    }

    public struct QueryError: LocalizedError {
        public let errorDescription: String?
    }

    struct Reply<D: Decodable>: Decodable {
        struct GraphQLError: Decodable { let message: String }
        let data: D?
        let errors: [GraphQLError]?
    }

    enum Response {
        struct Nodes<T: Decodable>: Decodable { let nodes: [T] }
        struct Login: Decodable { let login: String }
        struct Review: Decodable {
            let state: String
            let author: Login?
            /// Only in the opinionated reviews of `back` and `asks`.
            let body: String?
        }
        struct Label: Decodable { let name: String }
        struct Thread: Decodable {
            let isResolved: Bool
            let isOutdated: Bool
            var isOpenOnCurrentCode: Bool { !isResolved && !isOutdated }
        }
        /// The first 100 review threads and the count of them all.
        struct Threads: Decodable {
            let totalCount: Int?
            let nodes: [Thread]
            /// A thread past the first 100 is not read, so it counts as unresolved: auto merge waits for it (MRG-1).
            var unresolved: Int { nodes.filter(\.isOpenOnCurrentCode).count + max(0, (totalCount ?? 0) - nodes.count) }
        }
        struct Repo: Decodable {
            let nameWithOwner: String
            let isArchived: Bool?
            let viewerDefaultMergeMethod: String?
        }
        struct RollupState: Decodable { let state: String }
        struct Commit: Decodable {
            struct Inner: Decodable { let statusCheckRollup: RollupState? }
            let commit: Inner
        }
        struct Mine: Decodable {
            let id: String
            let lastEditedAt: Date?
            let number: Int
            let title: String
            let url: URL
            let isDraft: Bool
            let baseRefName: String
            let headRefName: String
            let headRefOid: String
            let body: String?
            let updatedAt: Date
            let reviewDecision: String?
            let mergeStateStatus: String
            let repository: Repo
            let labels: Nodes<Label>
            let reviewThreads: Threads
            let latestReviews: Nodes<Review>
            let commits: Nodes<Commit>
        }
        struct Submitted: Decodable { let submittedAt: Date? }
        struct Count: Decodable { let totalCount: Int }
        /// Who is asked: the login only for a user.
        struct Requested: Decodable {
            struct Reviewer: Decodable { let login: String? }
            let createdAt: Date?
            let requestedReviewer: Reviewer?
        }
        /// A search hit; empty for a hit that is not a PR, so every field is optional.
        struct Theirs: Decodable {
            let id: String?
            let number: Int?
            let title: String?
            let body: String?
            let updatedAt: Date?
            let url: URL?
            let isDraft: Bool?
            let baseRefName: String?
            let headRefName: String?
            let headRefOid: String?
            let author: Login?
            let repository: Repo?
            let latestReviews: Nodes<Review>?
            let latestOpinionatedReviews: Nodes<Review>?
            let commits: Nodes<Commit>?
            let reviewDecision: String?
            let viewerLatestReview: Submitted?
            let pending: Count?
            let reviewRequests: Nodes<Requested>?
            let timelineItems: Nodes<Requested>?
        }
        struct Viewer: Decodable {
            let login: String
            let avatarUrl: URL?
            let pullRequests: Page
        }
        struct Page: Decodable {
            let pageInfo: MergedSearch.Response.PageInfo
            let nodes: [Mine]
        }
        struct Own: Decodable { let viewer: Viewer }
        struct Searches: Decodable {
            let viewer: Login
            let search: Nodes<Theirs>?
            let back: Nodes<Theirs>?
            let asks: Nodes<Theirs>?
        }
        struct Path: Decodable { let path: String }
        struct Files: Decodable {
            let id: String
            let headRefOid: String
            let changedFiles: Int
            let files: Nodes<Path>
        }
        struct Body: Decodable {
            let id: String
            let lastEditedAt: Date?
            let body: String
        }
    }

    /// The `data` of a GraphQL reply. GraphQL errors throw.
    static func payload<D: Decodable>(_ json: Data) throws -> D {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let r = try decoder.decode(Reply<D>.self, from: json)
        if let errors = r.errors, !errors.isEmpty {
            throw QueryError(errorDescription: errors.map(\.message).joined(separator: "\n"))
        }
        guard let data = r.data else { throw QueryError(errorDescription: "GitHub returned no data.") }
        return data
    }

    /// Parses the reply to `bodyQuery`. A PR that no longer exists comes back as null and is left out.
    public static func parseBodies(_ json: Data) throws -> Bodies {
        let d: Response.Nodes<Response.Body?> = try payload(json)
        return Dictionary(d.nodes.compactMap { $0.map { ($0.id, PRBody(edited: $0.lastEditedAt, text: $0.body)) } },
                          uniquingKeysWith: { $1 })
    }

    /// Puts the replies of one fetch together. My PRs: repos that are not archived, newest update first. A PR's body is the
    /// one in the reply, else the one in `bodies` when the PR was not edited since, else missing.
    static func snapshot(_ pages: [Response.Viewer], _ searches: Response.Searches?, teamKeys: [String] = [],
                         bodies: Bodies = [:]) throws -> Snapshot {
        // `gh auth switch` can run between two calls.
        guard let v = pages.first, (pages.map(\.login) + [searches?.viewer.login ?? v.login]).allSatisfy({ $0 == v.login }) else {
            throw QueryError(errorDescription: "The GitHub account of gh changed during the fetch.")
        }
        // A PR on two pages counts once, with its later state.
        var ids = Set<String>()
        let own = pages.reversed().flatMap(\.pullRequests.nodes).filter { ids.insert($0.id).inserted }
        var known: Bodies = [:], missing: [String] = []
        let prs = own.filter { $0.repository.isArchived != true }.map { n in
            // Logins compare without case, as GitHub does; the first spelling stays.
            var seen = Set<String>()
            let approvers = n.latestReviews.nodes.filter { $0.state == "APPROVED" }.compactMap { $0.author?.login }
                .filter { seen.insert($0.lowercased()).inserted }.sorted { $0.lowercased() < $1.lowercased() }
            let body = n.body.map { PRBody(edited: n.lastEditedAt, text: $0) }
                ?? bodies[n.id].flatMap { $0.edited == n.lastEditedAt ? $0 : nil }
            if let body { known[n.id] = body } else { missing.append(n.id) }
            return PullRequest(repo: n.repository.nameWithOwner, number: n.number, title: n.title, url: n.url,
                               base: n.baseRefName, isDraft: n.isDraft, updatedAt: n.updatedAt,
                               reviewDecision: n.reviewDecision, approvals: approvers.count,
                               rollupState: n.commits.nodes.last?.commit.statusCheckRollup?.state,
                               linearKeys: LinearKeys.extract(title: n.title, branch: n.headRefName, body: body?.text ?? "",
                                                              teamKeys: teamKeys),
                               headOid: n.headRefOid, mergeStateStatus: n.mergeStateStatus,
                               unresolvedThreads: n.reviewThreads.unresolved,
                               labels: n.labels.nodes.map(\.name),
                               defaultMergeMethod: n.repository.viewerDefaultMergeMethod ?? "MERGE",
                               headRef: n.headRefName, author: v.login, approvers: approvers)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        func mine(_ r: Response.Review) -> Bool { r.author?.login.caseInsensitiveCompare(v.login) == .orderedSame }
        // GH-7: a change request that the user wrote (no marker) never comes back.
        let back = (searches?.back?.nodes ?? []).filter {
            ($0.latestOpinionatedReviews?.nodes ?? []).contains {
                mine($0) && $0.state == "CHANGES_REQUESTED" && endsWithMarker($0.body ?? "")
            }
        }
        func asksUser(_ r: Response.Requested) -> Bool { r.requestedReviewer?.login?.caseInsensitiveCompare(v.login) == .orderedSame }
        /// The open request of a hit of `asks`. The list of open requests guards against a late search index.
        /// `viewerLatestReviewRequest` is one request only, so a later one to a team could hide the user's.
        func request(_ n: Response.Theirs) -> ReviewRequest? {
            guard n.reviewRequests?.nodes.contains(where: asksUser) == true else { return nil }
            let at = n.timelineItems?.nodes.last(where: asksUser)?.createdAt
            let submitted = n.viewerLatestReview?.submittedAt
            if let at, let submitted, at <= submitted { return nil }
            let opinion = n.latestOpinionatedReviews?.nodes.first(where: mine)
            return ReviewRequest(at: at, reviewedBefore: submitted != nil || opinion != nil,
                                 approvedByUser: opinion?.state == "APPROVED", enoughApprovals: n.reviewDecision == "APPROVED",
                                 changesAskedByUser: opinion?.state == "CHANGES_REQUESTED" && !endsWithMarker(opinion?.body ?? ""),
                                 reviewInProgress: (n.pending?.totalCount ?? 0) > 0 || (n.viewerLatestReview != nil && submitted == nil))
        }
        let asks = searches?.asks?.nodes ?? []
        let requests = Dictionary(asks.compactMap { n in n.url.flatMap { url in request(n).map { (url, $0) } } }, uniquingKeysWith: { $1 })
        var listed = Set<URL>()
        func candidate(_ n: Response.Theirs, byAuthors: Bool) -> ApproveCandidate? {
            guard let number = n.number, let url = n.url, let author = n.author?.login, let repo = n.repository,
                  let isDraft = n.isDraft, let base = n.baseRefName, let head = n.headRefOid else { return nil }
            // GitHub's search index can be minutes behind a new review; the reviews in the reply are not. The user's
            // approval needs no second one, and the user's change request must not get an approval (GH-5).
            // `asks` has no `latestReviews`: `ApproveRules.stop` decides which reviews end a later request.
            let decided = (n.latestReviews?.nodes ?? []).contains {
                ["APPROVED", "CHANGES_REQUESTED"].contains($0.state) && mine($0)
            }
            guard !decided, listed.insert(url).inserted else { return nil }
            return ApproveCandidate(
                id: n.id ?? "", number: number, url: url, repo: repo.nameWithOwner, author: author, isDraft: isDraft, base: base,
                headOid: head, headRef: n.headRefName ?? "",
                rollupState: n.commits?.nodes.last?.commit.statusCheckRollup?.state,
                title: n.title ?? "", body: n.body ?? "", updatedAt: n.updatedAt, byAuthors: byAuthors, request: requests[url])
        }
        // A PR in both counts once, as one of the authors.
        let candidates = ((searches?.search?.nodes ?? []) + back).compactMap { candidate($0, byAuthors: true) }
            + asks.filter { $0.url.map { requests[$0] != nil } ?? false }.compactMap { candidate($0, byAuthors: false) }
        return Snapshot(user: GitHubUser(login: v.login, avatarURL: v.avatarUrl), prs: prs, approveCandidates: candidates,
                        bodies: known, missingBodies: missing)
    }
}
