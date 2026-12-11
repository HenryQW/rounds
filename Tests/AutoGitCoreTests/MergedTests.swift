import Foundation
import Testing
@testable import AutoGitCore

private let t0 = Date(timeIntervalSince1970: 1796637600)  // 2026-12-07T10:00:00Z, a Monday
private let day: TimeInterval = 86_400

private func merged(_ repo: String, _ number: Int, daysAgo: Double, openHours: Double = 1) -> MergedPR {
    let at = t0.addingTimeInterval(-daysAgo * day)
    return MergedPR(repo: repo, number: number, title: "Add a thing", url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                    createdAt: at.addingTimeInterval(-openHours * 3600), mergedAt: at)
}

/// A search reply with the PRs `numbers` on this page.
private func reply(issueCount: Int, numbers: Range<Int>, next: String?) -> Data {
    let cursor = next.map { "\"" + $0 + "\"" } ?? "null"
    let nodes = numbers.map {
        """
        {"number": \($0), "title": "PR \($0)", "url": "https://github.com/acme/api/pull/\($0)",
         "createdAt": "2026-12-01T10:00:00Z", "mergedAt": "2026-12-02T10:00:00Z", "repository": {"nameWithOwner": "acme/api"}}
        """
    }
    return Data("""
        {"data": {"search": {"issueCount": \(issueCount), "pageInfo": {"hasNextPage": \(next != nil), "endCursor": \(cursor)},
         "nodes": [\(nodes.joined(separator: ","))]}}}
        """.utf8)
}

@Test func aWindowOverTheSearchLimitSplitsInHalves() {
    let year = DateInterval(start: t0.addingTimeInterval(-365 * day), end: t0)
    #expect(MergedSearch.split(year, issueCount: 1000) == nil)
    let halves = MergedSearch.split(year, issueCount: 1001)
    #expect(halves == [DateInterval(start: year.start, end: year.start.addingTimeInterval(182.5 * day)),
                       DateInterval(start: year.start.addingTimeInterval(182.5 * day), end: t0)])
    // A window that cannot get shorter does not split again.
    #expect(MergedSearch.split(DateInterval(start: t0, duration: 1), issueCount: 5000) == nil)
    #expect(MergedSearch.search(DateInterval(start: t0.addingTimeInterval(-day), end: t0))
            == "is:pr is:merged author:@me merged:2026-12-06T10:00:00+00:00..2026-12-07T10:00:00+00:00")
}

@Test func fetchAsksHalvesOfABigWindowAndPagesThroughEach() async throws {
    let window = DateInterval(start: t0.addingTimeInterval(-365 * day), end: t0)
    let firstHalf = MergedSearch.search(MergedSearch.split(window, issueCount: 1001)![0])
    var asked: [String] = []
    let prs = try await MergedSearch.fetch(window) { search, after in
        asked.append(after ?? (search == firstHalf ? "first half" : search == MergedSearch.search(window) ? "whole" : "second half"))
        switch (search, after) {
        case (MergedSearch.search(window), _): return reply(issueCount: 1500, numbers: 0..<2, next: "w2")
        case (firstHalf, nil): return reply(issueCount: 900, numbers: 1..<3, next: "c2")
        case (firstHalf, "c2"?): return reply(issueCount: 900, numbers: 3..<4, next: nil)
        default: return reply(issueCount: 600, numbers: 10..<11, next: nil)
        }
    }
    // The whole window's first page is not kept: its halves list every hit.
    #expect(asked == ["whole", "first half", "c2", "second half"])
    #expect(prs.map(\.number) == [1, 2, 3, 10])
    #expect(prs[0] == MergedPR(repo: "acme/api", number: 1, title: "PR 1", url: URL(string: "https://github.com/acme/api/pull/1")!,
                               createdAt: Date(timeIntervalSince1970: 1796119200), mergedAt: Date(timeIntervalSince1970: 1796205600)))
}

@Test func fetchWindowsAskOnlyWhatTheRecordLacks() {
    let from = t0.addingTimeInterval(-90 * day)
    // First fetch: the whole range.
    #expect(MergedSearch.windows(from: from, now: t0, stored: nil, recent: true) == [DateInterval(start: from, end: t0)])
    let stored = MergedSpan(since: t0.addingTimeInterval(-30 * day), until: t0.addingTimeInterval(-2 * 3600), fetchedAt: t0)
    // Refresh: the older span the range needs, and from one day before the last fetch to now.
    #expect(MergedSearch.windows(from: from, now: t0, stored: stored, recent: true) == [
        DateInterval(start: from, end: stored.since), DateInterval(start: stored.until.addingTimeInterval(-day), end: t0),
    ])
    // A range change: only the missing older span; none when the record covers the range.
    #expect(MergedSearch.windows(from: from, now: t0, stored: stored, recent: false) == [DateInterval(start: from, end: stored.since)])
    #expect(MergedSearch.windows(from: t0.addingTimeInterval(-7 * day), now: t0, stored: stored, recent: false).isEmpty)
}

@Test func statsCountWeeksReposAndTheMedianForARangeAndARepo() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.firstWeekday = 2  // Monday
    let prs = [
        merged("acme/api", 1, daysAgo: 0, openHours: 2), merged("acme/api", 2, daysAgo: 1, openHours: 4),
        merged("acme/api", 3, daysAgo: 8, openHours: 30), merged("acme/web", 4, daysAgo: 9, openHours: 10),
        merged("acme/web", 5, daysAgo: 20), merged("acme/infra", 6, daysAgo: 3), merged("acme/billing", 7, daysAgo: 4),
        merged("acme/mobile", 8, daysAgo: 5), merged("acme/docs", 9, daysAgo: 6), merged("acme/auth", 10, daysAgo: 6),
        merged("acme/api", 11, daysAgo: 40),  // before the range
    ]
    let from = t0.addingTimeInterval(-28 * day)
    let s = MergedStats(prs, from: from, to: t0, repo: nil, calendar: calendar)
    #expect(s.total == 10 && s.repoCount == 7)
    #expect(s.perWeek == 2.5)
    // From the Monday of the first day's week to this Monday; empty weeks are 0.
    #expect(s.weeks.map(\.start) == (0...4).map { t0.addingTimeInterval(Double($0 - 4) * 7 * day - 10 * 3600) })
    #expect(s.weeks.map(\.count) == [0, 1, 2, 6, 1])
    // The range starts on a Monday, so the first week is full; it ends at 10:00 on a Monday, so the current week has 1 day.
    #expect(s.weeks.map(\.days) == [7, 7, 7, 7, 1] && s.weeks.map(\.isPart) == [false, false, false, false, true])
    // A range that starts on a Thursday: the first week has Thursday to Sunday.
    let thursday = MergedStats(prs, from: from.addingTimeInterval(3 * day), to: t0, repo: nil, calendar: calendar)
    #expect(thursday.weeks.map(\.days) == [4, 7, 7, 7, 1])
    #expect(thursday.weeks.map(\.partText) == ["Part week, 4 of 7 days", nil, nil, nil, "Part week, 1 of 7 days"])
    // A range that ends on a Sunday evening: the current week is full.
    let sunday = MergedStats(prs, from: from, to: t0.addingTimeInterval(-11 * 3600), repo: nil, calendar: calendar)
    #expect(sunday.weeks.map(\.days) == [7, 7, 7, 7])
    // By count, then name; the top 5, then one row for the rest.
    #expect(s.repos.map(\.label) == ["acme/api", "acme/web", "acme/auth", "acme/billing", "acme/docs", "2 more"])
    #expect(s.repos.map(\.count) == [3, 2, 1, 1, 1, 2])
    #expect(s.repos.last?.repo == nil)

    // A repo filter changes the numbers and the weeks, not the repo rows.
    let api = MergedStats(prs, from: from, to: t0, repo: "acme/api", calendar: calendar)
    #expect(api.total == 3 && api.repoCount == 1 && api.medianOpen == 4 * 3600)
    #expect(api.weeks.map(\.count) == [0, 0, 1, 1, 1])
    #expect(api.repos == s.repos)
    #expect(MergedStats(prs, from: from, to: t0, repo: "acme/web", calendar: calendar).medianOpen == 5.5 * 3600)
    #expect(MergedStats([], from: from, to: t0, repo: nil, calendar: calendar).medianOpen == nil)
    #expect([1800, 5 * 3600, 1.6 * day].map(MergedStats.durationText) == ["30 min", "5.0 h", "1.6 d"])
}
