import AutoGitCore

/// The pull requests of Last Call that the user opened (spec 3.2). A mark holds the reasons that the pull request had
/// then. The pill rings again only for a reason that is new: a reason that went away is no news.
struct SeenPullRequests: Equatable {
    /// The reasons the user saw, by pull request id (its URL).
    private(set) var reasons: [String: Set<String>]

    init(_ stored: [String: [String]] = [:]) { reasons = stored.mapValues(Set.init) }

    /// The form the user defaults keep.
    var stored: [String: [String]] { reasons.mapValues { $0.sorted() } }

    func contains(_ pr: PRRow) -> Bool {
        reasons[pr.id].map { Set(pr.reasons.map(\.text)).isSubset(of: $0) } ?? false
    }

    mutating func mark(_ prs: [PRRow]) {
        for pr in prs { reasons[pr.id] = Set(pr.reasons.map(\.text)) }
    }

    /// Drops the marks of pull requests that left the list, so that one that comes back rings again and the store does
    /// not grow. Call it only with a list that is known: no answer from GitHub is not an empty list.
    mutating func keep(_ current: [PRRow]) {
        let ids = Set(current.map(\.id))
        reasons = reasons.filter { ids.contains($0.key) }
    }
}
