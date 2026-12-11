import Foundation

/// The details of one of the user's PRs, which My PRs shows when a row opens (PRS-9, D34): the checks of the last
/// commit, the reviews and the unresolved threads. One small call for that PR only, so the pass stays small (D19).
public struct PRDetails: Equatable, Sendable {
    /// A failed or running check. A passed check is only counted.
    public struct Check: Equatable, Sendable {
        public let name: String
        /// The check's page; nil when GitHub gives none.
        public let url: URL?

        public init(name: String, url: URL?) {
            self.name = name
            self.url = url
        }
    }

    /// A reviewer and the state of their latest review; PENDING for a requested reviewer (a user or a team).
    public struct Review: Equatable, Sendable {
        public let login: String
        public let state: String

        public init(login: String, state: String) {
            self.login = login
            self.state = state
        }

        /// D26: changes requested needs the user (orange), approved is done (green), the rest waits (grey).
        public var tone: RowMark.Tone {
            switch state {
            case "CHANGES_REQUESTED": .needsUser
            case "APPROVED": .ready
            default: .muted
            }
        }

        /// "changes requested", "approved", "pending".
        public var text: String { state.lowercased().replacingOccurrences(of: "_", with: " ") }
    }

    /// The commit that the checks belong to; empty when the PR has no commit.
    public var headOid: String
    public var failed: [Check]
    public var running: [Check]
    public var passed: Int
    /// The latest review of each reviewer, then the requested reviewers (PENDING).
    public var reviews: [Review]
    public var unresolvedThreads: Int
    /// Checks after the first 100, which the query does not list.
    public var unseenChecks = 0

    public init(headOid: String = "", failed: [Check] = [], running: [Check] = [], passed: Int = 0, reviews: [Review] = [],
                unresolvedThreads: Int = 0) {
        self.headOid = headOid
        self.failed = failed
        self.running = running
        self.passed = passed
        self.reviews = reviews
        self.unresolvedThreads = unresolvedThreads
    }

    /// shortcut: the first 100 checks and threads; a PR with more shows only those.
    public static let query = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          commits(last: 1) { nodes { commit { oid statusCheckRollup { contexts(first: 100) { totalCount nodes {
            __typename
            ... on CheckRun { name status conclusion detailsUrl }
            ... on StatusContext { context state targetUrl }
          } } } } } }
          latestReviews(first: 50) { nodes { author { login } state } }
          reviewRequests(first: 20) { nodes { requestedReviewer { __typename ... on User { login } ... on Team { name } } } }
          reviewThreads(first: 100) { nodes { isResolved } }
        }
      }
    }
    """

    /// `gh` arguments for one PR ("acme/web", 881). `-F` sends the number as an integer.
    public static func arguments(repo: String, number: Int) -> [String] {
        let parts = repo.split(separator: "/", maxSplits: 1).map(String.init)
        return ["api", "graphql", "-f", "query=\(query)", "-f", "owner=\(parts.first ?? "")", "-f", "name=\(parts.last ?? "")",
                "-F", "number=\(number)"]
    }

    static let failedConclusions: Set<String> = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]

    private enum Response {
        struct Nodes<T: Decodable>: Decodable { let nodes: [T] }
        struct Login: Decodable { let login: String }
        /// A CheckRun or a StatusContext; the fields of the other kind are nil.
        struct Context: Decodable {
            let __typename: String
            let name: String?
            let status: String?
            let conclusion: String?
            let detailsUrl: String?
            let context: String?
            let state: String?
            let targetUrl: String?
        }
        struct Contexts: Decodable {
            let totalCount: Int?
            let nodes: [Context]
        }
        struct Rollup: Decodable { let contexts: Contexts }
        struct Commit: Decodable {
            struct Inner: Decodable {
                let oid: String
                let statusCheckRollup: Rollup?
            }
            let commit: Inner
        }
        struct Review: Decodable {
            let author: Login?
            let state: String
        }
        struct Reviewer: Decodable {
            let login: String?
            let name: String?
        }
        struct Request: Decodable { let requestedReviewer: Reviewer? }
        struct Thread: Decodable { let isResolved: Bool }
        struct PR: Decodable {
            let commits: Nodes<Commit>
            let latestReviews: Nodes<Review>
            let reviewRequests: Nodes<Request>
            let reviewThreads: Nodes<Thread>
        }
        struct Repo: Decodable { let pullRequest: PR? }
        struct DataField: Decodable { let repository: Repo? }
    }

    /// Parses the reply to `query`. GraphQL errors and a missing PR throw. A requested reviewer replaces their earlier
    /// review: GitHub asks them again.
    public static func parse(_ json: Data) throws -> PRDetails {
        let data: Response.DataField = try GitHubData.payload(json)
        guard let pr = data.repository?.pullRequest else {
            throw GitHubData.QueryError(errorDescription: "GitHub did not find the PR.")
        }
        var d = PRDetails(unresolvedThreads: pr.reviewThreads.nodes.filter { !$0.isResolved }.count)
        if let commit = pr.commits.nodes.last?.commit {
            d.headOid = commit.oid
            let contexts = commit.statusCheckRollup?.contexts
            d.unseenChecks = max(0, (contexts?.totalCount ?? 0) - (contexts?.nodes.count ?? 0))
            for c in contexts?.nodes ?? [] {
                if c.__typename == "CheckRun", let name = c.name {
                    let check = Check(name: name, url: c.detailsUrl.flatMap { URL(string: $0) })
                    if c.status != "COMPLETED" {
                        d.running.append(check)
                    } else if failedConclusions.contains(c.conclusion ?? "") {
                        d.failed.append(check)
                    } else {
                        d.passed += 1
                    }
                } else if c.__typename == "StatusContext", let name = c.context {
                    let check = Check(name: name, url: c.targetUrl.flatMap { URL(string: $0) })
                    switch c.state {
                    case "FAILURE", "ERROR": d.failed.append(check)
                    case "PENDING", "EXPECTED": d.running.append(check)
                    default: d.passed += 1
                    }
                }
            }
        }
        let requested = pr.reviewRequests.nodes.compactMap { $0.requestedReviewer.flatMap { $0.login ?? $0.name } }
        let asked = Set(requested.map { $0.lowercased() })
        d.reviews = pr.latestReviews.nodes.compactMap { r in
            r.author.flatMap { asked.contains($0.login.lowercased()) ? nil : Review(login: $0.login, state: r.state) }
        } + requested.map { Review(login: $0, state: "PENDING") }
        return d
    }
}

/// The details that My PRs fetched, one entry a PR (PRS-9). An entry belongs to a head commit: a new commit fetches
/// again. Opening a row fetches again when its details are older than `maxAge`.
public struct PRDetailsCache: Sendable {
    public enum Entry: Equatable, Sendable {
        case loading
        case loaded(PRDetails, at: Date)
        case failed(String)
    }

    public static let maxAge: TimeInterval = 60

    private var entries: [URL: (head: String, entry: Entry)] = [:]

    public init() {}

    /// The entry of this head commit; nil when the PR has none, or one of an older commit.
    public func entry(_ url: URL, head: String) -> Entry? {
        entries[url].flatMap { $0.head == head ? $0.entry : nil }
    }

    /// No fetch while one runs or while the details are fresh; a failure fetches again.
    public func needsFetch(_ url: URL, head: String, now: Date) -> Bool {
        switch entry(url, head: head) {
        case .loading?: false
        case .loaded(_, let at)?: now.timeIntervalSince(at) >= Self.maxAge
        case .failed?, nil: true
        }
    }

    public mutating func set(_ entry: Entry, _ url: URL, head: String) {
        entries[url] = (head, entry)
    }
}
