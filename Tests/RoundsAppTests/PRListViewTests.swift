import Foundation
import Testing
@testable import AutoGit
@testable import AutoGitCore

@MainActor @Test func aFoldedSectionHidesItsRowsFromTheArrowKeys() {
    func row(_ id: String) -> PRRow { PRRow(id: id, mark: .merged, title: id, subtitle: "") }
    func sections(_ title: String) -> [PRSection] {
        var fold = PRSection.Fold(id: "passes", label: "1 pass", rows: [row("b")])
        fold.open = true
        return [PRSection(id: "day 1", title: title, rows: [row("a")], folds: [fold]), PRSection(id: "day 0", title: "Yesterday", rows: [row("c")])]
    }
    let state = PRListState()
    #expect(state.visibleRows(sections("Today")).map(\.id) == ["a", "b", "c"])
    state.toggled = ["day 1"]
    #expect(state.visibleRows(sections("Today")).map(\.id) == ["c"])
    // The fold is of the section, not of its title.
    #expect(state.visibleRows(sections("Earlier today")).map(\.id) == ["c"])
    // A search opens a folded section.
    state.query = "a"
    #expect(state.visibleRows(sections("Today")).count == 3)
}

/// The view draws and VoiceOver reads the same fields of a row.
@MainActor @Test func aRowLosesNoFact() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try ActionStore(path: folder.appending(path: "auto-git.sqlite")), now = Date()
    try Demo.seed(store, now: now, activity: .busy)

    let prs = Demo.snapshot(now: now).prs, mine = PRList.myPRs(prs, config: Demo.config).flatMap(\.rows)
    #expect(mine.count == prs.count)
    for pr in prs {
        let row = try #require(mine.first { $0.url == pr.url }), spoken = PRRowView.spoken(row)
        #expect(PRRowView.label(row) == (row.status == nil ? "" : "\(pr.isDraft ? "Draft" : "Ready to merge"), ") + pr.title)
        let approvals = pr.isDraft ? [] : [pr.approvals == 1 ? "1 approval" : "\(pr.approvals) approvals"]
        for fact in ["\(pr.repo) #\(pr.number)", "into \(pr.base)"] + approvals + pr.linearKeys { #expect(spoken.contains(fact), "\(fact)") }
    }

    func rows(_ fold: PRSection.Fold) -> [PRRow] { fold.rows + fold.folds.flatMap(rows) }
    let since = ActivityFeed.start(now: now, calendar: .current)
    let activity = ActivityFeed.sections(try store.activity(since: since, dryRun: false, hiding: nil), now: now, calendar: .current, visit: nil)
        .flatMap { $0.rows + $0.folds.flatMap(rows) }
    #expect(activity.contains { !$0.notes.isEmpty } && activity.contains { !$0.reasons.isEmpty })
    for row in mine + activity {
        let spoken = PRRowView.spoken(row)
        #expect(PRRowView.label(row).contains(row.title))
        for fact in [row.status?.text, row.subtitle, row.time?.text].compactMap({ $0 }) + row.reasons.map(\.text) + row.notes {
            #expect(spoken.contains(fact), "\(row.title): \(fact)")
        }
    }
}
