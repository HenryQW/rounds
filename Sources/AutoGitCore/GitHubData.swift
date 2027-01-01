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

/// One GraphQL call that feeds My PRs, the merge function and, when asked, the approve function.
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

    /// The search fields of `query(_:withBodies:)`. With a reviewer, `back` finds the PRs with a change request that
    /// the user reviewed, so a PR comes back to the reviewer after a new commit, and `asks` finds the PRs of
    /// `requestAuthors` that ask the user by name (a request to a team does not count). With no authors, `q` and `back`
    /// are left out: without an `author:` they find every PR.
    public static func searchFields(_ s: ApproveSettings, now: Date = .now) -> [String] {
        (s.authors.isEmpty ? [] : ["q=" + approveSearch(s, now: now)])
            + (s.authors.isEmpty || s.reviewer.isEmpty ? []
                : ["back=" + search("reviewed-by:@me review:changes_requested", authors: s.authors, s, now: now)])
            + (s.readsRequests ? ["asks=" + search("user-review-requested:@me", authors: s.requestAuthors, s, now: now)] : [])
    }

    /// The query of a pass whose variables are `searchFields(s)`, or of a refresh with no search (nil).
    public static func query(_ s: ApproveSettings?, withBodies: Bool) -> String {
        guard let s else { return query(withApprove: false, withBodies: withBodies) }
        return query(withApprove: !s.authors.isEmpty, withBodies: withBodies, approveBodies: !s.skipKeywords.isEmpty,
                     withBack: !s.reviewer.isEmpty, withAsks: s.readsRequests)
    }

    /// `gh api graphql -f query=<this> [-f <searchFields>]`. `states: OPEN` leaves out closed and merged PRs.
    /// `viewer.pullRequests` answers in about 1.2 s, the search API in about 2 s (measured 2026-12-07), so My PRs
    /// asks without the approve search. Bodies are most of the bytes, so they come only `withBodies` (D19), and the
    /// search's only `approveBodies`, for skip keywords (D39). `withBack` adds the second search of `searchFields` (D64).
    /// It reads the opinionated reviews: `latestReviews` drops the user's change request when a review is requested again,
    /// and shows a later comment in its place. `withAsks` adds the search for review requests (D72), also without the
    /// others. The user sees no pending review but their own, so `pending` counts only those.
    /// shortcut: first 100 PRs of each list; page through if a list grows past that.
    public static func query(withApprove: Bool, withBodies: Bool, approveBodies: Bool = false, withBack: Bool = false,
                             withAsks: Bool = false) -> String {
        func search(_ name: String, _ reviews: String) -> String {
            """
              \(name) {
                nodes { ... on PullRequest {
                  id number title\(approveBodies ? " body" : "") url isDraft baseRefName\(withBack || withAsks ? " headRefName" : "") headRefOid updatedAt author { login }
                  repository { nameWithOwner }
                  \(reviews)
                  commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
                } }
              }
            """
        }
        var approve = withApprove ? search("search(query: $q, type: ISSUE, first: 100)", "latestReviews(first: 100) { nodes { author { login } state } }") : ""
        if withApprove, withBack {
            approve += "\n" + search("back: search(query: $back, type: ISSUE, first: 100)",
                                     "latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }")
        }
        if withAsks {
            approve += (approve.isEmpty ? "" : "\n") + search("asks: search(query: $asks, type: ISSUE, first: 100)", """
                reviewDecision viewerLatestReview { submittedAt } pending: reviews(states: PENDING, first: 1) { totalCount }
                      reviewRequests(first: 100) { nodes { requestedReviewer { ... on User { login } } } }
                      latestOpinionatedReviews(first: 100) { nodes { author { login } state body } }
                      timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 100) { nodes { ... on ReviewRequestedEvent {
                        createdAt requestedReviewer { ... on User { login } }
                      } } }
                """)
        }
        let variables = (withApprove ? ["$q"] + (withBack ? ["$back"] : []) : []) + (withAsks ? ["$asks"] : [])
        return """
        query\(variables.isEmpty ? "" : "(\(variables.map { $0 + ": String!" }.joined(separator: ", ")))") {
          viewer {
            login avatarUrl
            pullRequests(states: OPEN, first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) {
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
        \(approve)
        }
        """
    }

    /// `gh api graphql -f query=<this> -f ids[]=<id> ...`: the bodies of the PRs in `Snapshot.missingBodies`.
    public static let bodyQuery = "query($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequest { id lastEditedAt body } } }"

    /// `gh api graphql -f query=<this> -f ids[]=<id> ...`: the changed files of the approve candidates that pass every
    /// other rule, only with Skip paths (D40). 100 PRs a call at most. The head commit shows whether the files are of
    /// the commit that the search checked.
    public static let filesQuery = """
        query($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequest {
          id headRefOid changedFiles files(first: 100) { nodes { path } } } } }
        """

    /// The changed files of one PR: the listed paths, the count, and the head commit that they are of.
    public typealias Files = (paths: [String], count: Int, head: String)

    /// Parses the reply to `filesQuery`, by node id.
    public static func parseFiles(_ json: Data) throws -> [String: Files] {
        let d: Response.Nodes<Response.Files?> = try payload(json)
        return Dictionary(d.nodes.compactMap { $0.map { ($0.id, ($0.files.nodes.map(\.path), $0.changedFiles, $0.headRefOid)) } },
                          uniquingKeysWith: { $1 })
    }

    /// Reads the snapshot of a pass, or of a refresh with no search (`approve` nil), and the PR bodies that `bodies` lacks
    /// (GH-4). `ask(query, fields)` runs one call and returns the reply; its error stops the fetch.
    public static func fetch(approve: ApproveSettings?, teamKeys: [String] = [], bodies: Bodies = [:],
                             ask: (_ query: String, _ fields: [String]) async throws -> Data) async throws -> Snapshot {
        let json = try await ask(query(approve, withBodies: bodies.isEmpty), approve.map { searchFields($0) } ?? [])
        let snap = try parse(json, teamKeys: teamKeys, bodies: bodies)
        guard !snap.missingBodies.isEmpty else { return snap }
        let more = try await ask(bodyQuery, snap.missingBodies.map { "ids[]=\($0)" })
        return try parse(json, teamKeys: teamKeys, bodies: bodies.merging(parseBodies(more)) { $1 })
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
            let pullRequests: Nodes<Mine>
        }
        struct DataField: Decodable {
            let viewer: Viewer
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

    /// Parses the response. My PRs: repos that are not archived, newest update first. A PR's body is the one in the
    /// response, else the one in `bodies` when the PR was not edited since, else missing.
    public static func parse(_ json: Data, teamKeys: [String] = [], bodies: Bodies = [:]) throws -> Snapshot {
        let data: Response.DataField = try payload(json)
        let v = data.viewer
        var known: Bodies = [:], missing: [String] = []
        let prs = v.pullRequests.nodes.filter { $0.repository.isArchived != true }.map { n in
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
        let back = (data.back?.nodes ?? []).filter {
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
        let asks = data.asks?.nodes ?? []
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
        let candidates = ((data.search?.nodes ?? []) + back).compactMap { candidate($0, byAuthors: true) }
            + asks.filter { $0.url.map { requests[$0] != nil } ?? false }.compactMap { candidate($0, byAuthors: false) }
        return Snapshot(user: GitHubUser(login: v.login, avatarURL: v.avatarUrl), prs: prs, approveCandidates: candidates,
                        bodies: known, missingBodies: missing)
    }
}
