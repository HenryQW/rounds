import Foundation
import SwiftUI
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
    // A click during the search does not change what shows after it.
    state.toggle(sections("Today")[0])
    state.toggle(sections("Today")[1])
    state.query = ""
    #expect(state.visibleRows(sections("Today")).map(\.id) == ["c"])
    state.toggle(sections("Today")[0])
    #expect(state.visibleRows(sections("Today")).count == 3)
}

@MainActor @Test func aRowDrawsItsNotesItsLinearKeysAndItsAvailableIcons() throws {
    func drawn(icons: [RowCommand] = [], _ change: (inout PRRow) -> Void = { _ in }) throws -> Data {
        var row = PRRow(id: "a", mark: .merged, title: "Title", subtitle: "acme/api #1")
        change(&row)
        let image = ImageRenderer(content: PRRowView(row: row, state: PRListState(), commands: icons).frame(width: 600))
        return try #require(image.nsImage?.tiffRepresentation)
    }
    let plain = try drawn()
    // Two pictures of one row can differ by 4 bytes. The icon, the smallest change, is 48.
    func changes(_ picture: Data) -> Bool { picture.count != plain.count || zip(picture, plain).count { $0 != $1 } > 20 }
    #expect(changes(try drawn { $0.notes = ["HTTP 405"] }))
    #expect(!changes(try drawn()))
    #expect(changes(try drawn { $0.issues = [IssueLink(key: "ABC-12", url: URL(string: "https://linear.app/acme/issue/ABC-12")!)] }))
    #expect(changes(try drawn(icons: [RowCommand(title: "Merge", symbol: "arrow.triangle.merge") {}])))
    #expect(!changes(try drawn(icons: [RowCommand(title: "Merge", symbol: "arrow.triangle.merge", available: false) {}])))
}

@Test @MainActor func aLaterPassTriesOnlyWhatTheRulesDoNow() {
    var c = ConfigFields()
    (c.merge.enabled, c.approve.enabled, c.approve.authors, c.approve.reviewer) = (true, true, ["octocat"], "")
    #expect(AutoGitModel.retries(isOn: true, c) == [.merge, .approve])
    #expect(AutoGitModel.retries(isOn: false, c) == [])
    // With a reviewer, a pass asks for a review and approves nothing.
    c.approve.reviewer = "bot:Checker"
    #expect(AutoGitModel.retries(isOn: true, c) == [.merge])
    c.merge.enabled = false
    #expect(AutoGitModel.retries(isOn: true, c) == [])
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
