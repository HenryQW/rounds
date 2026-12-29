import Foundation

/// The one summary notification of a fetch or a pass (NTF-1, D33).
public struct Notice: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    /// What a live pass or a manual merge or close did: the PRs of each action that worked, and the actions that failed.
    public struct Done: Equatable, Sendable {
        public var merged: [URL] = []
        public var approved: [URL] = []
        public var queued: [URL] = []
        public var closed: [URL] = []
        public var errors = 0

        public init() {}

        /// Adds one action and its gh error. A skip did nothing.
        public mutating func add(_ action: Pass.Action, error: String?) {
            if case .skip = action { return }
            if error != nil { errors += 1; return }
            switch action {
            case .merge(let pr, _): merged.append(pr.url)
            case .approve(let pr): approved.append(pr.url)
            case .review(let pr, _, _, _): queued.append(pr.url)
            case .close(let pr): closed.append(pr.url)
            case .skip: break
            }
        }
    }

    /// `prs` with each UNKNOWN merge state replaced by the last known one. GitHub computes the merge state lazily, so a PR
    /// in conflict reads UNKNOWN for one fetch after each push to its base, then DIRTY again: without this, each base
    /// push would report the same conflict again.
    public static func steady(_ prs: [PullRequest], known: [URL: String]) -> [PullRequest] {
        prs.map { pr in
            var pr = pr
            if pr.mergeStateStatus == "UNKNOWN", let k = known[pr.url] { pr.mergeStateStatus = k }
            return pr
        }
    }

    /// The last merge state that is not UNKNOWN of each PR, for `steady`.
    public static func known(_ prs: [PullRequest], previous: [URL: String]) -> [URL: String] {
        var k = previous.filter { url, _ in prs.contains { $0.url == url } }
        for pr in prs where pr.mergeStateStatus != "UNKNOWN" { k[pr.url] = pr.mergeStateStatus }
        return k
    }

    /// The summary of the user's open PRs `before` and `after` a fetch, and of what a pass did; nil when nothing changed.
    /// A change counts when a PR that was open before and is not a draft now has CI that became failing, a merge state that
    /// became DIRTY, or a review decision that became CHANGES_REQUESTED or APPROVED; a PR that House Rules merged counts too.
    /// The title is "Pass failed" with a pass `error`, else "N PRs changed" with a change, else "Pass done" when the
    /// pass did something.
    public static func summary(before: [PullRequest], after: [PullRequest], done: Done? = nil, error: String? = nil) -> Notice? {
        if let error { return Notice(title: "Pass failed", body: error) }
        let old = Dictionary(before.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        var failing = 0, conflicts = 0, changes = 0, approved = 0
        var changed = Set<URL>()
        for pr in after where !pr.isDraft {
            guard let was = old[pr.url] else { continue }
            let marks = [pr.ci == .failing && was.ci != .failing,
                         pr.mergeStateStatus == "DIRTY" && was.mergeStateStatus != "DIRTY",
                         pr.reviewDecision == "CHANGES_REQUESTED" && was.reviewDecision != "CHANGES_REQUESTED",
                         pr.reviewDecision == "APPROVED" && was.reviewDecision != "APPROVED"]
            if marks[0] { failing += 1 }
            if marks[1] { conflicts += 1 }
            if marks[2] { changes += 1 }
            if marks[3] { approved += 1 }
            if marks.contains(true) { changed.insert(pr.url) }
        }
        let d = done ?? Done()
        let parts = [(failing, "CI failing"), (conflicts, "merge conflicts"), (changes, "changes requested"),
                     (approved + d.approved.count, "approved"), (d.queued.count, "queued for review"), (d.merged.count, "merged"),
                     (d.closed.count, "closed"), (d.errors, d.errors == 1 ? "error" : "errors")]
        let body = parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        guard !body.isEmpty else { return nil }
        // A merge shows as a pass action, unless the fetch also found a change: then it is one of the changed PRs.
        if changed.isEmpty { return Notice(title: "Pass done", body: body) }
        let n = changed.union(d.merged).count
        return Notice(title: "\(n) \(n == 1 ? "PR" : "PRs") changed", body: body)
    }
}
