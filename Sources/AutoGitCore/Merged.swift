import Foundation

/// One PR that the user merged, as GitHub search lists it and the record keeps it (table `merged_prs`, MGD-2).
public struct MergedPR: Equatable, Sendable {
    public var repo: String
    public var number: Int
    public var title: String
    public var url: URL
    public var createdAt: Date
    public var mergedAt: Date

    public init(repo: String, number: Int, title: String, url: URL, createdAt: Date, mergedAt: Date) {
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.createdAt = createdAt
        self.mergedAt = mergedAt
    }
}

/// The time span that `merged_prs` covers (table `merged_sync`): every merge from `since` to `until` is stored.
public struct MergedSpan: Equatable, Sendable {
    public let since: Date
    /// The end of the last fetch of the recent merges: the page says "Updated" this time.
    public let until: Date
    /// The end of the last fetch of any span.
    public let fetchedAt: Date

    public init(since: Date, until: Date, fetchedAt: Date) {
        self.since = since
        self.until = until
        self.fetchedAt = fetchedAt
    }
}

/// The time range of the Merged page.
public enum MergedRange: Int, CaseIterable, Sendable {
    case days30 = 30, days90 = 90, year = 365

    /// The picker option, short as in Stocks, so the toolbar fits at the 600 pt minimum width; VoiceOver reads `phrase`.
    public var title: String {
        switch self {
        case .days30: "1M"
        case .days90: "3M"
        case .year: "1Y"
        }
    }

    /// For the subtitle: "30 in 90 days".
    public var phrase: String {
        switch self {
        case .days30: "30 days"
        case .days90: "90 days"
        case .year: "1 year"
        }
    }

    public func start(now: Date) -> Date { now.addingTimeInterval(-Double(rawValue) * 86_400) }
}

/// The GitHub search for the user's merged PRs (MGD-3): `gh api graphql -f query=<query> -f q=<search> [-f after=<cursor>]`.
/// No bodies: the page needs only the repo and the times.
public enum MergedSearch {
    /// GitHub search lists at most this many hits of one query.
    public static let limit = 1000

    public static let query = """
        query($q: String!, $after: String) {
          search(query: $q, type: ISSUE, first: 100, after: $after) {
            issueCount
            pageInfo { hasNextPage endCursor }
            nodes { ... on PullRequest { number title url createdAt mergedAt repository { nameWithOwner } } }
          }
        }
        """

    /// The search for the merges in a window; both ends count.
    public static func search(_ window: DateInterval) -> String {
        "is:pr is:merged author:@me merged:\(stamp(window.start))..\(stamp(window.end))"
    }

    /// GitHub search takes a time with an offset after the date.
    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'+00:00'"
        return f.string(from: date)
    }

    /// The windows to ask in place of `window` when its search found `issueCount` hits: the two halves when GitHub cannot
    /// list them all, else nil. A window of less than 2 s does not split.
    public static func split(_ window: DateInterval, issueCount: Int) -> [DateInterval]? {
        guard issueCount > limit, window.duration >= 2 else { return nil }
        let middle = window.start.addingTimeInterval((window.duration / 2).rounded(.down))
        return [DateInterval(start: window.start, end: middle), DateInterval(start: middle, end: window.end)]
    }

    /// The windows that a fetch asks (MGD-3). With no stored span: `from` to now. Else the span older than `since` when
    /// `from` needs it, and with `recent`, from one day before `until` to now (merges that search indexed late).
    public static func windows(from: Date, now: Date, stored: MergedSpan?, recent: Bool) -> [DateInterval] {
        guard let stored else { return [DateInterval(start: min(from, now), end: now)] }
        var out: [DateInterval] = []
        if from < stored.since { out.append(DateInterval(start: from, end: stored.since)) }
        if recent { out.append(DateInterval(start: min(stored.until.addingTimeInterval(-86_400), now), end: now)) }
        return out
    }

    /// Every merge in `window`, page by page; a window with more than 1000 hits is asked in halves. `ask(search, cursor)`
    /// runs the query and returns the reply; its error stops the fetch.
    public static func fetch(_ window: DateInterval, ask: (_ search: String, _ after: String?) async throws -> Data) async throws
        -> [MergedPR] {
        let text = Self.search(window)
        var page = try parse(try await ask(text, nil))
        if let halves = split(window, issueCount: page.issueCount) {
            var out: [MergedPR] = []
            for half in halves { out += try await fetch(half, ask: ask) }
            return out
        }
        var out = page.prs
        while let cursor = page.next {
            page = try parse(try await ask(text, cursor))
            out += page.prs
        }
        return out
    }

    public struct Page: Equatable, Sendable {
        public let issueCount: Int
        public let prs: [MergedPR]
        /// The cursor of the next page; nil on the last page.
        public let next: String?
    }

    enum Response {
        struct DataField: Decodable { let search: Search }
        struct Search: Decodable {
            let issueCount: Int
            let pageInfo: PageInfo
            let nodes: [Node]
        }
        struct PageInfo: Decodable {
            let hasNextPage: Bool
            let endCursor: String?
        }
        struct Repo: Decodable { let nameWithOwner: String }
        /// A search hit; empty for a hit that is not a PR, so every field is optional.
        struct Node: Decodable {
            let number: Int?
            let title: String?
            let url: URL?
            let createdAt: Date?
            let mergedAt: Date?
            let repository: Repo?
        }
    }

    /// Parses one reply to `query`. GraphQL errors throw.
    public static func parse(_ json: Data) throws -> Page {
        let data: Response.DataField = try GitHubData.payload(json)
        let s = data.search
        let prs = s.nodes.compactMap { n -> MergedPR? in
            guard let number = n.number, let url = n.url, let created = n.createdAt, let merged = n.mergedAt,
                  let repo = n.repository?.nameWithOwner else { return nil }
            return MergedPR(repo: repo, number: number, title: n.title ?? "", url: url, createdAt: created, mergedAt: merged)
        }
        return Page(issueCount: s.issueCount, prs: prs, next: s.pageInfo.hasNextPage ? s.pageInfo.endCursor : nil)
    }

    /// The repo's merged PRs since `from` on github.com (MGD-1).
    public static func webURL(repo: String, from: Date) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return URL(string: "https://github.com/pulls?q=is%3Apr+is%3Amerged+author%3A%40me+repo%3A\(repo)+merged%3A%3E%3D\(f.string(from: from))")
    }
}

/// The numbers and charts of the Merged page for one range and an optional repo (MGD-1).
public struct MergedStats: Equatable, Sendable {
    public struct Week: Equatable, Sendable, Identifiable {
        public let start: Date
        public let count: Int
        /// The days of the week in the range: fewer than 7 for a part week, the first or the current one (D32).
        public let days: Int
        public var id: Date { start }
        public var isPart: Bool { days < 7 }
        /// The tooltip and VoiceOver text of a part week: "Part week, 4 of 7 days"; nil for a full week.
        public var partText: String? { isPart ? "Part week, \(days) of 7 days" : nil }
    }

    public struct Repo: Equatable, Sendable, Identifiable {
        /// Nil for the "N more" row.
        public let repo: String?
        public let label: String
        public let count: Int
        public var id: String { repo ?? "" }
    }

    /// The repos that show by name; the others share one "N more" row.
    public static let topRepos = 5

    public let total: Int
    public let repoCount: Int
    /// The median time from open to merge; nil with no merge.
    public let medianOpen: TimeInterval?
    public let perWeek: Double
    /// One bucket a week from the week of `from` to the week of `to`; weeks start on the calendar's first weekday. A day
    /// that the range touches counts as a day of its week.
    public let weeks: [Week]
    /// Every repo in the range, whatever the repo filter: by count, then name; the top 5, then one "N more" row.
    public let repos: [Repo]

    /// `repo` filters the numbers and the weeks, not the repo rows.
    public init(_ prs: [MergedPR], from: Date, to: Date, repo: String?, calendar: Calendar) {
        let inRange = prs.filter { $0.mergedAt >= from && $0.mergedAt <= to }
        let shown = repo.map { r in inRange.filter { $0.repo == r } } ?? inRange
        total = shown.count
        repoCount = Set(shown.map(\.repo)).count
        let times = shown.map { $0.mergedAt.timeIntervalSince($0.createdAt) }.sorted()
        if times.isEmpty {
            medianOpen = nil
        } else {
            let middle = times.count / 2
            medianOpen = times.count % 2 == 1 ? times[middle] : (times[middle - 1] + times[middle]) / 2
        }
        let days = max(to.timeIntervalSince(from) / 86_400, 1)
        perWeek = Double(shown.count) / (days / 7)

        var counts: [Date: Int] = [:]
        for pr in shown {
            if let start = calendar.dateInterval(of: .weekOfYear, for: pr.mergedAt)?.start { counts[start, default: 0] += 1 }
        }
        var weeks: [Week] = []
        var start = calendar.dateInterval(of: .weekOfYear, for: from)?.start ?? from
        while start <= to {
            guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: start), next > start else {
                weeks.append(Week(start: start, count: counts[start] ?? 0, days: 7))
                break
            }
            let first = calendar.startOfDay(for: max(start, from)), last = calendar.startOfDay(for: min(next.addingTimeInterval(-1), to))
            let days = (calendar.dateComponents([.day], from: first, to: last).day ?? 6) + 1
            weeks.append(Week(start: start, count: counts[start] ?? 0, days: days))
            start = next
        }
        self.weeks = weeks

        let byRepo = Dictionary(grouping: inRange, by: \.repo).map { (repo: $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.repo < $1.repo }
        let rest = byRepo.dropFirst(Self.topRepos)
        repos = byRepo.prefix(Self.topRepos).map { Repo(repo: $0.repo, label: $0.repo, count: $0.count) }
            + (rest.isEmpty ? [] : [Repo(repo: nil, label: "\(rest.count) more", count: rest.reduce(0) { $0 + $1.count })])
    }

    /// "45 min", "5.2 h", "1.6 d".
    public static func durationText(_ seconds: TimeInterval) -> String {
        if seconds < 3600 { return "\(max(Int((seconds / 60).rounded()), 1)) min" }
        if seconds < 86_400 { return String(format: "%.1f h", seconds / 3600) }
        return String(format: "%.1f d", seconds / 86_400)
    }
}
