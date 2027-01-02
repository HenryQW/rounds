import AppKit
import SwiftUI
import TestDefaults
import Testing
@testable import AutoGit
@testable import AutoGitCore

/// The Activity page over a record in a temp folder and settings in memory, never the app's. The clock starts at noon.
@MainActor private final class Page {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    let defaults = MemoryDefaults()
    let store: SharedStore
    let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    var now: Date
    private(set) var model: ActivityModel!

    init(visit: ActivityVisit? = nil) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = SharedStore(path: folder.appending(path: "auto-git.sqlite"))
        now = start
        launch(visit: visit)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A new model, as after a start of the app.
    func launch(visit: ActivityVisit? = nil) {
        model = ActivityModel(store: store, visit: visit ?? ActivityVisit(defaults: defaults), now: { [unowned self] in now })
    }

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func open(_ minutes: Double) async {
        now = at(minutes)
        model.open()
        await model.loading?.value
    }

    func close(_ minutes: Double) {
        now = at(minutes)
        model.close()
    }

    @discardableResult
    func pass(_ minutes: Double, _ actions: [Pass.Action] = [], dryRun: Bool = false, error: String? = nil) throws -> Int64 {
        let record = try store.get(), at = at(minutes)
        let id = try record.beginPass(source: .app, trigger: dryRun ? .dryRun : .schedule, dryRun: dryRun, at: at)
        for a in actions { try record.insert(a.record(passID: id, error: error, at: at, dryRun: dryRun)) }
        try record.finishPass(id, at: at, error: nil)
        return id
    }

    /// The titles of the rows by section.
    var shown: [String] { titles(model.sections) }
    func titles(_ sections: [PRSection]) -> [String] {
        sections.map { "\($0.id.hasPrefix("day") ? "day" : $0.id): " + $0.rows.map(\.title).joined(separator: ", ") }
    }
    var new: [String]? { model.sections.first { $0.id == "new" }?.rows.map(\.title) }
}

private func candidate(_ n: Int) -> ApproveCandidate {
    ApproveCandidate(number: n, url: URL(string: "https://github.com/acme/api/pull/\(n)")!, repo: "acme/api", author: "octocat",
                     isDraft: false, base: "main", headOid: "a\(n)", rollupState: "SUCCESS", title: "PR \(n)")
}
private func approve(_ n: Int) -> Pass.Action { .approve(candidate(n)) }
private func skip(_ n: Int, _ reason: String) -> Pass.Action {
    .skip(url: candidate(n).url, who: "octocat", reason: reason, title: "PR \(n)")
}

/// A pass that asked Checker to review PR `n`, with its notice in the record.
@MainActor private func review(_ n: Int, _ page: Page, _ minutes: Double) throws -> EventNotice {
    try page.pass(minutes, [.review(candidate(n), reviewer: "bot:Checker", reasons: [])])
    let event = Events.review(candidate(n), reviewer: "bot:Checker", reasons: [], config: ConfigFields(), at: page.at(minutes))
    try page.store.get().apply(event, at: page.at(minutes))
    return try #require(try page.store.get().eventNotices().first { $0.number == n })
}

@MainActor @Test func theFirstVisitShowsNothingAsNew() async throws {
    let page = try Page()
    try page.pass(-5, [approve(1)])
    await page.open(0)
    #expect(page.shown == ["waiting: ", "day: PR 1"])
    // The visit ends at the last good load, not when the page closes: the user did not see what came after it.
    page.close(30)
    #expect(page.defaults.object(forKey: ActivityVisit.key) as? Date == page.at(0))
}

@MainActor @Test func aFailureShowsThatALaterPassTriesItOnlyWhenTheAppDoes() async throws {
    let page = try Page()
    try page.pass(-5, [approve(1)], error: "HTTP 422")
    await page.open(0)
    #expect(page.model.sections.first?.rows.first?.notes == ["HTTP 422"])
    page.model.retries = { [.approve] }
    await page.open(1)
    #expect(page.model.sections.first?.rows.first?.notes == ["HTTP 422", "A later pass tries again if the rules allow it."])
}

@MainActor @Test func aReturnWithinTenMinutesKeepsTheVisit() async throws {
    let page = try Page()
    try page.pass(-5, [approve(1)])
    await page.open(0)
    page.close(1)
    try page.pass(5, [approve(2)])
    await page.open(20)
    #expect(page.new == ["PR 2"])

    page.close(21)
    await page.open(30)
    #expect(page.new == ["PR 2"])
    page.close(31)
    await page.open(41)
    #expect(page.new == nil && page.shown == ["waiting: ", "day: PR 2, PR 1"])
}

@MainActor @Test func aNewRowDoesNotMoveTheVisitWhileThePageIsOpen() async throws {
    let page = try Page()
    page.defaults.set(page.at(-60), forKey: ActivityVisit.key)
    try page.pass(-30, [approve(1)])
    await page.open(0)
    try page.pass(20, [approve(2)])
    page.now = page.at(20)
    page.model.reloadIfShown()
    await page.model.loading?.value
    #expect(page.new == ["PR 2", "PR 1"])
    // Also at the second load after it.
    page.model.reloadIfShown()
    await page.model.loading?.value
    #expect(page.new == ["PR 2", "PR 1"])
    // Quit closes the page too, and the next start reads what it saved.
    page.close(25)
    page.launch()
    await page.open(26)
    #expect(page.new == nil)
}

@MainActor @Test func demoModeSavesNoVisit() async throws {
    let page = try Page(visit: ActivityVisit(defaults: nil, since: Date(timeIntervalSince1970: 0)))
    try page.pass(-5, [approve(1)])
    await page.open(0)
    #expect(page.new == ["PR 1"])
    page.close(30)
    #expect(page.defaults.object(forKey: ActivityVisit.key) == nil)
}

@MainActor @Test func theNewestLoadWins() async throws {
    let page = try Page()
    try page.pass(-5, [approve(1)])
    try page.pass(-4, [approve(2)], dryRun: true)
    page.model.open()
    let first = page.model.loading
    page.now = page.at(1)
    page.model.scope = .dryRuns
    await page.model.loading?.value
    await first?.value
    #expect(first?.isCancelled == true && page.model.updated == page.at(1) && page.shown == ["day: PR 2"])
}

@MainActor @Test func aFailedReadSaysSoAndSavesNoVisit() async throws {
    let page = try Page()
    try FileManager.default.createDirectory(at: page.store.path, withIntermediateDirectories: true)
    await page.open(0)
    // Not "empty": the page did not get an answer.
    #expect(page.model.error?.hasPrefix("Cannot read the record: ") == true && page.model.updated == nil)
    page.close(1)
    #expect(page.defaults.object(forKey: ActivityVisit.key) == nil)

    try FileManager.default.removeItem(at: page.store.path)
    await page.open(2)
    #expect(page.model.error == nil && page.model.updated == page.at(2))
}

@MainActor @Test func aQueuedReviewShowsAsSentAfterTheSweep() async throws {
    let page = try Page()
    _ = try review(1, page, -5)
    func status() -> String? { page.model.sections.flatMap(\.rows).first?.status?.text }
    await page.open(0)
    #expect(status() == "Queued for Checker")

    var config = ConfigFields()
    (config.approve.enabled, config.approve.reviewer, config.approve.authors) = (true, "bot:Checker", ["octocat"])
    config.events.command = ["/nonexistent/notify"]
    let sweep = EventSweep(store: page.store, calls: .init(isOn: { true }, isStarted: { true }, settings: { config }, orca: { _ in .running },
                                                           mergeCommit: { _ in nil }, send: { _, _ in nil }, log: { _, _ in }))
    await sweep.run()
    page.model.reloadIfShown()
    await page.model.loading?.value
    #expect(status() == "Sent to Checker for review")
}

@MainActor @Test func sendAgainTakesTheReviewOutOfFailed() async throws {
    let page = try Page()
    for n in [2, 1] {
        let notice = try review(n, page, Double(-4 - n))
        for _ in 1...Events.maxTries { _ = try page.store.get().eventFailed(notice, error: "status 1", at: notice.at) }
    }
    let workflow = WorkflowModel(store: page.store)
    workflow.reload()
    workflow.sendEvents = { page.model.reloadIfShown() }
    await page.open(0)
    let row = try #require(page.model.sections.first { $0.id == "failed" }?.rows.first)

    let view = ActivityPage(model: page.model, dryRun: DryRunModel(store: page.store, activity: page.model), workflow: workflow,
                            list: PRListState(), openPage: { _ in })
    let command = try #require(view.commands(row).first)
    #expect(command.title == "Send Again" && command.isButton)
    #expect(page.shown == ["failed: PR 1, PR 2", "waiting: ", "day: "])
    command.action()
    await page.model.loading?.value
    // Only the review of the row.
    #expect(page.shown == ["failed: PR 2", "waiting: ", "day: PR 1"])
    // A row that did not fail has no button.
    #expect(try view.commands(#require(page.model.sections.last?.rows.first)).isEmpty)
}

@MainActor @Test func aPassLoadsItsRowsWhenItOpens() async throws {
    let page = try Page()
    try page.pass(-5, [approve(1), skip(2, "draft")])
    await page.open(0)
    func line() throws -> PRSection.Fold {
        try #require(page.model.shown(page.model.sections, "").last?.folds.last?.folds.first)
    }
    #expect(try line().passID != nil && line().rows.isEmpty)
    await page.model.open(try line())?.value
    #expect(try line().rows.map(\.title) == ["PR 1", "PR 2"])
}

/// The menu of the scope can be in the overflow menu, and a dry run must not look like a live pass.
@MainActor @Test func theLineUnderTheTitleSaysWhichRunsThePageShows() {
    #expect(ActivityPage.subtitle(.live, hasDryRun: false).hasPrefix("Live passes"))
    #expect(ActivityPage.subtitle(.live, hasDryRun: true).hasPrefix("The last dry run, then the live passes"))
    for hasDryRun in [false, true] {
        let line = ActivityPage.subtitle(.dryRuns, hasDryRun: hasDryRun)
        #expect(line.hasPrefix("Dry runs") && line.contains("nothing on GitHub"))
    }
}

@MainActor @Test func anOpenPassKeepsItsRowsWhenTheScopeChanges() async throws {
    let page = try Page()
    let live = try page.pass(-5, [approve(1), skip(2, "draft")]), dry = try page.pass(-4, [approve(3)], dryRun: true)
    func line(_ id: Int64) -> PRSection.Fold? { page.model.shown(page.model.sections, "").flatMap(\.folds).flatMap(\.folds).first { $0.passID == id } }
    func show(_ scope: ActivityModel.Scope) async {
        page.model.scope = scope
        await page.model.loading?.value
    }
    await page.open(0)
    await page.model.open(try #require(line(live)))?.value
    await show(.dryRuns)
    await page.model.open(try #require(line(dry)))?.value
    #expect(line(dry)?.rows.map(\.status?.text) == ["Would approve"])
    await show(.live)
    #expect(line(live)?.rows.map(\.title) == ["PR 1", "PR 2"])
    await show(.dryRuns)
    #expect(line(dry)?.rows.map(\.status?.text) == ["Would approve"])
}

@MainActor @Test func aSearchErrorGoesAfterAGoodSearch() async throws {
    let page = try Page()
    try page.pass(-5, [skip(1, "draft")])
    await page.open(0)
    // SQLite refuses a pattern of more than 50,000 bytes.
    for next in ["draft", ""] {
        page.model.search(String(repeating: "x", count: 60_000))
        await page.model.searching?.value
        #expect(page.model.error?.hasPrefix("Cannot read the record: ") == true)
        page.model.search(next)
        await page.model.searching?.value
        #expect(page.model.error == nil)
    }
}

/// What a pass did is in the text colour, and its time is quiet.
@MainActor @Test func theResultOfAPassIsDarkerThanItsTime() throws {
    func darkest(label: String, note: String) throws -> CGFloat {
        var fold = PRSection.Fold(id: "pass 1", label: label, rows: [])
        (fold.note, fold.passID) = (note, 1)
        let list = PRListView(title: "", subtitle: "", sections: [PRSection(id: "day", title: "", rows: [], folds: [fold])], state: PRListState(),
                              commands: { _ in [] }, details: { _ in AnyView(EmptyView()) }) { EmptyView() }
        let view = NSHostingView(rootView: list.frame(width: 520, height: 160))
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 160)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        // The alpha counts: the window draws no background.
        return (0..<image.pixelsHigh).flatMap { y in (0..<image.pixelsWide).map { x in
            image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { 1 - $0.alphaComponent * (1 - $0.brightnessComponent) } ?? 1
        } }.min() ?? 1
    }
    let time = try darkest(label: "MMMM", note: ""), result = try darkest(label: "", note: "MMMM")
    #expect(time < 0.9 && result < time - 0.1, "time \(time), result \(result)")
}

@MainActor @Test func aLateSearchAnswerIsDropped() async throws {
    let page = try Page()
    try page.pass(-20, [skip(1, "draft")])
    try page.pass(-10, [skip(2, "needs approval")])
    try page.pass(-5)
    await page.open(0)
    page.model.search("draft")
    let first = page.model.searching
    page.model.search("needs approval")
    await page.model.searching?.value
    await first?.value
    #expect(page.titles(page.model.shown(page.model.sections, "needs approval")) == ["earlier: PR 2"])
    // The answer comes after the user emptied the field.
    page.model.search("draft")
    let late = page.model.searching
    page.model.search("")
    await late?.value
    #expect(page.titles(page.model.shown(page.model.sections, "draft")) == [])
    #expect(page.model.shown(page.model.sections, "") == page.model.sections)
}
