import Foundation
import Testing
@testable import AutoGitCore

/// 2026-12-09, a Wednesday, 00:00 UTC.
private let midnight = Date(timeIntervalSince1970: 1_796_774_400)
private func at(_ hour: Int, _ minute: Int = 0, day: Int = 0) -> Date {
    midnight.addingTimeInterval(TimeInterval(((day * 24 + hour) * 60 + minute) * 60))
}

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = .gmt
    c.locale = Locale(identifier: "en_US")
    return c
}()

private func mine(_ n: Int, _ title: String = "") -> PullRequest {
    var p = mergeablePR()
    (p.repo, p.number, p.title, p.headOid) = ("acme/api", n, title.isEmpty ? "Mine \(n)" : title, "head\(n)")
    p.url = URL(string: "https://github.com/acme/api/pull/\(n)")!
    return p
}

private func theirs(_ n: Int, head: String = "abc") -> ApproveCandidate {
    ApproveCandidate(number: n, url: URL(string: "https://github.com/acme/web/pull/\(n)")!, repo: "acme/web", author: "octocat",
                     isDraft: false, base: "dev", headOid: head, rollupState: "SUCCESS", title: "Theirs \(n)")
}

private func merge(_ n: Int) -> Pass.Action { .merge(mine(n), arguments: []) }
private func review(_ n: Int, _ reasons: [String] = []) -> Pass.Action { .review(theirs(n), reviewer: "bot:Checker", reasons: reasons) }
private func notMerged(_ n: Int, _ reason: String) -> Pass.Action { .skip(url: mine(n).url, who: "merge", reason: reason, title: "Mine \(n)") }
/// Auto Review skips the user's own PR.
private func notReviewedOwn(_ n: Int) -> Pass.Action { .skip(url: mine(n).url, who: "octocat", reason: "your own PR", title: "Mine \(n)") }
private func notReviewed(_ n: Int, _ reason: String) -> Pass.Action { .skip(url: theirs(n).url, who: "octocat", reason: reason, title: "Theirs \(n)") }

/// A record in a temp folder, written as the app writes it, and the page that a reader sees.
private final class Record {
    let path = FileManager.default.temporaryDirectory.appending(path: "auto-git-\(UUID().uuidString)/auto-git.sqlite")
    var store: ActionStore

    init() throws { store = try ActionStore(path: path) }
    deinit { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }

    /// One pass of 2 seconds. `failing`: the errors of its actions by PR number.
    @discardableResult
    func pass(_ time: Date, _ actions: [Pass.Action] = [], failing: [Int: String] = [:], error: String? = nil,
              trigger: PassTrigger = .schedule) throws -> Int64 {
        let dry = trigger == .dryRun
        let id = try store.beginPass(source: .app, trigger: trigger, dryRun: dry, at: time)
        for action in actions {
            if case .review(let pr, let reviewer, let reasons, let asked) = action, !dry {
                try store.apply(Events.review(pr, reviewer: reviewer, reasons: reasons, requestedAt: asked, config: ConfigFields(), at: time), at: time)
            }
            var r = action.record(passID: id, error: nil, at: time.addingTimeInterval(1), dryRun: dry)
            if r.kind != .skip, let error = r.number.flatMap({ failing[$0] }) { (r.ok, r.detail) = (false, error) }
            try store.insert(r)
        }
        try store.finishPass(id, at: time.addingTimeInterval(2), error: error)
        return id
    }

    func sections(_ now: Date, visit: Date? = nil, dryRun: Bool = false, hiding: Int64? = nil) throws -> [PRSection] {
        let since = ActivityFeed.start(now: now, calendar: utc)
        return ActivityFeed.sections(try store.activity(since: since, dryRun: dryRun, hiding: hiding), now: now, calendar: utc, visit: visit)
    }

    func page(_ now: Date, visit: Date? = nil, dryRun: Bool = false) throws -> [String] { text(try sections(now, visit: visit, dryRun: dryRun)) }
}

private func clean(_ s: String) -> String { s.replacing("\u{202f}", with: " ") }

/// The page as lines: a title, its rows, and the lines that open.
private func text(_ sections: [PRSection]) -> [String] {
    sections.flatMap { s in
        [clean(s.title) + (s.note.map { " (\(clean($0)))" } ?? "")] + s.rows.map { "- " + text($0) } + s.folds.map { "> " + text($0) }
    }
}

private func text(_ row: PRRow) -> String {
    let time: String? = switch row.time {
    case .clock(let d): d.formatted(Date.ISO8601FormatStyle().time(includingFractionalSeconds: false).timeSeparator(.colon)).prefix(5).description
    case .age: "age"
    case nil: nil
    }
    return clean(([row.title, row.status?.text] + row.reasons.map(\.text) + [row.subtitle.isEmpty ? nil : row.subtitle] + row.notes + [time])
        .compactMap { $0 }.joined(separator: " | "))
}

private func text(_ fold: PRSection.Fold) -> String {
    clean(([fold.label, fold.note].compactMap { $0 } + (fold.counts.isEmpty ? [] : [fold.counts.map { "\($0.number) \($0.label)" }.joined(separator: ", ")]))
        .joined(separator: ": "))
}

@Test func aQuietDaySaysThatNothingWaitsAndNothingHappened() throws {
    let r = try Record()
    try r.pass(at(18, 14, day: -1), [merge(1)])
    for minute in [0, 10] { try r.pass(at(9, minute), [notMerged(2, "draft"), notMerged(3, "needs approval")]) }
    #expect(try r.page(at(9, 15)) == [
        "No reviews waiting for CI", "> 2 PRs skipped: 1 draft, 1 needs approval",
        "Today", "> 2 passes, nothing to do",
        "Yesterday", "- Mine 1 | Merged | acme/api #1 | 18:14", "> 1 pass",
    ])
    #expect(try r.sections(at(9, 15)).allSatisfy { $0.count == nil })
    #expect(try Record().page(at(9)).isEmpty)
}

@Test func aBusyDayShowsEachThingOneTime() throws {
    let r = try Record()
    try r.pass(at(9), [.approve(theirs(20)), merge(1)])
    try r.pass(at(10), [review(21, ["changes db/1.sql", "changes db/2.sql", "more than 100 changed files"]), notMerged(4, "draft")])
    try r.pass(at(11), [merge(2)], failing: [2: "HTTP 405"])
    try r.pass(at(11, 30), [.close(mine(5))], trigger: .manual)
    try r.pass(at(12), [notReviewed(22, "CI running"), notReviewed(23, "review requested; CI failing"), notReviewed(24, "review requested; no checks"),
                        merge(2), notMerged(4, "draft")], failing: [2: "HTTP 405"])
    let page = try r.sections(at(12, 5))
    #expect(text(page) == [
        "Failed", "- Mine 2 | Merge failed | acme/api #2 | HTTP 405 | 2 passes since 11:00 AM. A later pass tries again if the rules allow it. | 12:00",
        "Reviews waiting for CI to pass",
        "- Theirs 22 | CI running | acme/web #22 · octocat",
        "- Theirs 23 | CI failing | Review requested | acme/web #23 · octocat",
        "- Theirs 24 | No checks | Review requested | acme/web #24 · octocat",
        "> 1 other PR skipped: 1 draft",
        "Today",
        "- Mine 5 | Closed | acme/api #5 | 11:30",
        "- Theirs 21 | Queued for Checker | acme/web #21 · octocat | Risk paths: db/1.sql, db/2.sql | More than 100 changed files | 10:00",
        "- Mine 1 | Merged | acme/api #1 | 09:00",
        "- Theirs 20 | Approved | acme/web #20 · octocat | 09:00",
        "> 5 passes",
    ])
    // A group of a state has a count, and a day has none.
    #expect(page.map(\.count) == [1, 3, nil])
    // What holds now has a filled mark, but not a grey one ("No checks").
    #expect(page[0].rows[0].mark.filled && page[1].rows.map(\.mark.filled) == [true, true, false] && page[2].rows.allSatisfy { !$0.mark.filled })
    #expect(page[1].rows.map(\.status?.tone) == [.waits, .failed, .muted])
    #expect(page[2].folds[0].folds.map(text) == [
        "12:00 PM · Schedule: 4 skipped, 1 error", "11:30 AM · My PRs: 1 closed", "11:00 AM · Schedule: 1 error",
        "10:00 AM · Schedule: 1 picked for review, 1 skipped", "9:00 AM · Schedule: 1 approved, 1 merged",
    ])
}

@Test func aPassThatTheUserOpensHasEveryAction() throws {
    let r = try Record()
    try r.pass(at(9), [merge(1), merge(2), notMerged(3, "merge conflicts; needs approval")], failing: [2: "HTTP 405"])
    let id = try #require(try r.sections(at(9, 5)).last?.folds.first?.folds.first?.passID)
    let rows = ActivityFeed.rows(try r.store.actions(passID: id), dryRun: false, reviews: [])
    #expect(rows.map(text) == ["Mine 1 | Merged | acme/api #1 | 09:00", "Mine 2 | Merge failed | acme/api #2 | HTTP 405 | 09:00",
                               "Mine 3 | Merge conflicts | Needs approval | acme/api #3"])
}

// MARK: failures

@Test func ghErrorsInARowAreOneRow() throws {
    let r = try Record()
    try r.pass(at(9, 10), error: "gh exited with status 1. gh: id A")
    try r.pass(at(9, 20), error: "gh exited with status 1. gh: id B")
    #expect(try r.page(at(9, 26)).prefix(2) == [
        "Failed", "- Pass failed before any action | gh exited with status 1. gh: id B | Schedule | 2 passes since 9:10 AM | 09:20",
    ])
}

@Test func aPassErrorIsOpenUntilALaterPassWorks() throws {
    let r = try Record()
    try r.pass(at(9), error: "not signed in")
    try r.pass(at(9, 10), error: "gh: HTTP 502")
    try r.pass(at(9, 20), error: "gh: HTTP 502")
    // A merge from My PRs is no pass of the rules.
    try r.pass(at(9, 25), [merge(1)], trigger: .manual)
    #expect(try r.page(at(9, 26)).prefix(3) == [
        "Failed", "- Pass failed before any action | gh: HTTP 502 | Schedule | 2 passes since 9:10 AM | 09:20",
        "- Pass failed before any action | not signed in | Schedule | 09:00",
    ])
    try r.pass(at(9, 30))
    #expect(try r.page(at(9, 31)) == [
        "No reviews waiting for CI",
        "Today", "- Mine 1 | Merged | acme/api #1 | 09:25",
        "- Pass failed before any action | gh: HTTP 502 | Schedule | 2 passes since 9:10 AM | Worked again at 9:30 AM | 09:20",
        "- Pass failed before any action | not signed in | Schedule | Worked again at 9:30 AM | 09:00",
        "> 5 passes, 1 with nothing to do",
    ])
}

@Test func aPassThatStoppedAfterAnActionDoesNotSayBeforeAnyAction() throws {
    let r = try Record()
    try r.pass(at(9), [merge(1)], error: Pass.recordFailed)
    try r.pass(at(9, 10), error: Pass.recordFailed)
    #expect(try r.sections(at(9, 11))[0].rows.map(\.title) == ["Pass stopped"])
}

/// What each proof makes of the failure of `merge(1)` at 9:00: nil while it is open, else its last note.
private func ending(_ after: (Record) throws -> Void) throws -> String? {
    let r = try Record()
    try r.pass(at(9), [merge(1)], failing: [1: "HTTP 405"])
    try after(r)
    let sections = try r.sections(at(12))
    let rows = sections.flatMap(\.rows).filter { $0.status?.text == "Merge failed" }
    #expect(rows.count == 1)
    #expect((sections[0].title == "Failed") == [["HTTP 405"], ["HTTP 405", "A later pass tries again if the rules allow it."]].contains(rows[0].notes))
    return sections[0].title == "Failed" ? nil : rows[0].notes.last.map(clean)
}

@Test func aFailedActionIsOverOnlyWithAProof() throws {
    #expect(try ending { try $0.pass(at(10), [merge(1)]) } == "Worked again at 10:00 AM")
    #expect(try ending { try $0.pass(at(10), [merge(1)], trigger: .manual) } == "Worked again at 10:00 AM")
    #expect(try ending { try $0.pass(at(10), [.close(mine(1))], trigger: .manual) } == "Closed at 10:00 AM")
    #expect(try ending { try $0.pass(at(10), [notMerged(1, "CI running")]) } == "No error in the pass at 10:00 AM")
    #expect(try ending { r in
        try r.store.savePRs([mine(1)], at: at(8))
        try r.store.savePRs([], at: at(10))
    } == "No longer open since 10:00 AM")

    #expect(try ending { _ in } == nil)
    #expect(try ending { try $0.pass(at(10)) } == nil)
    // Auto Merge ran and did not have the PR.
    #expect(try ending { try $0.pass(at(10), [notMerged(2, "draft")]) } == nil)
    // Auto Review ran, not Auto Merge. It skips the user's own PR in each pass when the user is in Authors.
    #expect(try ending { try $0.pass(at(10), [notReviewed(2, "draft")]) } == nil)
    #expect(try ending { try $0.pass(at(10), [notReviewedOwn(1)]) } == nil)
    #expect(try ending { try $0.pass(at(10), [notMerged(2, "draft")], error: "gh: HTTP 502") } == nil)
    // A dry run tries nothing.
    #expect(try ending { try $0.pass(at(10), [merge(1)], trigger: .dryRun) } == nil)
    #expect(try ending { try $0.pass(at(10), [notMerged(1, "draft")], trigger: .dryRun) } == nil)
    #expect(try ending { try $0.pass(at(10), [.close(mine(2))], trigger: .manual) } == nil)
    for reason in ["House Rules was stopped", "House Rules was turned off", "Auto Merge is off", "cannot read current Auto Merge settings"] {
        #expect(try ending { try $0.pass(at(10), [notMerged(1, reason), notMerged(2, "draft")]) } == nil, "\(reason)")
        #expect(try ending { try $0.pass(at(10), [notMerged(2, reason)]) } == nil, "\(reason)")
    }
    // The stop does not hide the proof of the pass after it.
    #expect(try ending { r in
        try r.pass(at(10), [notMerged(1, "House Rules was stopped")])
        try r.pass(at(11), [notMerged(1, "needs approval")])
    } == "No error in the pass at 11:00 AM")
}

/// The record keeps the old name in these two reasons, so old and new passes have the same words in Activity.
@Test(arguments: ["stopped", "turned off"])
func aReasonWithTheOldNameShowsTheNewName(end: String) throws {
    let r = try Record(), saved = "House Rules was \(end)", shown = "Automation was \(end)"
    try r.pass(at(9), [notMerged(1, saved)])
    let records = try r.store.skips(matching: shown, since: at(0), dryRun: false)
    #expect(records.map(\.info?.reason) == [saved] && Pass.interruptions.contains(saved))
    let page = try r.page(at(9, 1)).joined(separator: "\n")
    #expect(page.contains(shown) && !page.contains("House Rules"), "\(page)")
    #expect(ActivityFeed.historyText(records[0], asked: .init([], [])) == "Not merged: \(shown)")
}

@Test func aMergeThatFailsInEachPassIsOneOpenFailureWithTheUserInAuthors() throws {
    let r = try Record()
    for minute in [0, 10, 20] { try r.pass(at(9, minute), [notReviewedOwn(1), merge(1)], failing: [1: "HTTP 405"]) }
    let failed = ["Failed", "- Mine 1 | Merge failed | acme/api #1 | HTTP 405 | 3 passes since 9:00 AM. A later pass tries again if the rules allow it. | 09:20"]
    let page = try r.page(at(9, 21))
    #expect(page.prefix(2) == failed[...] && page.count { $0.contains("Merge failed") } == 1)
    // Auto Merge is off now, and the PR is still open.
    try r.pass(at(9, 30), [notReviewedOwn(1)])
    #expect(try r.page(at(9, 31)).prefix(2) == ["Failed", "- Mine 1 | Merge failed | acme/api #1 | HTTP 405 | 3 passes since 9:00 AM | 09:20"])
}

@Test func aFailedApprovalIsOverOnlyWhenAutoReviewLooksAtThePRAgain() throws {
    let r = try Record()
    try r.pass(at(9), [.approve(theirs(20))], failing: [20: "HTTP 422"])
    // The PR is older than 72 hours now, or closed: the record does not say which.
    try r.pass(at(10), [notReviewed(21, "draft"), .approve(theirs(22))])
    #expect(try r.page(at(10, 1)).prefix(2) == ["Failed", "- Theirs 20 | Approval failed | acme/web #20 · octocat | HTTP 422 | 09:00"])
    try r.pass(at(11), [notReviewed(20, "has enough approvals")])
    #expect(try r.page(at(11, 1)).contains("- Theirs 20 | Approval failed | acme/web #20 · octocat | HTTP 422 | No error in the pass at 11:00 AM | 09:00"))
}

@Test func aFailureSaysThatALaterPassTriesAgainOnlyWhenItDoes() throws {
    let r = try Record()
    try r.pass(at(9), [merge(1)], failing: [1: "HTTP 405"])
    let live = try r.store.activity(since: at(0), dryRun: false, hiding: nil)
    let dry = ActivitySnapshot(since: live.since, dryRun: true, passes: live.passes, actions: live.actions, latest: live.latest,
                               failures: live.failures, moreFailures: false, reviews: [])
    func notes(_ s: ActivitySnapshot, _ retries: Set<ActionRecord.Kind>) -> [String]? {
        ActivityFeed.sections(s, now: at(9, 5), calendar: utc, visit: nil, retries: retries).first?.rows.first?.notes
    }
    #expect(notes(live, [.merge]) == ["HTTP 405", "A later pass tries again if the rules allow it."])
    #expect(notes(live, [.approve]) == ["HTTP 405"] && notes(dry, [.merge]) == ["HTTP 405"])
}

@Test func aFailedCloseIsNotOverWhenAPassSkipsThePR() throws {
    let r = try Record()
    try r.pass(at(9), [.close(mine(1))], failing: [1: "HTTP 403"], trigger: .manual)
    try r.pass(at(10), [notReviewedOwn(1), notMerged(1, "draft")])
    #expect(try r.page(at(10, 1)).prefix(2) == ["Failed", "- Mine 1 | Close failed | acme/api #1 | HTTP 403 | 09:00"])
    try r.pass(at(11), [.close(mine(1))], trigger: .manual)
    #expect(try r.page(at(11, 1)).contains("- Mine 1 | Close failed | acme/api #1 | HTTP 403 | Worked again at 11:00 AM | 09:00"))
}

@Test func failedSaysWhenItDoesNotShowEachOpenFailure() throws {
    let r = try Record(), all = ActivityFeed.maxOpen
    func failed(_ now: Date) throws -> PRSection { try #require(try r.sections(now).first { $0.id == "failed" }) }
    // PR 0 failed first and again in the last pass, so it is not the one that goes.
    try r.pass(at(8), [merge(0)], failing: [0: "HTTP 405"])
    try r.pass(at(9), (1..<all).map { merge($0) }, failing: Dictionary(uniqueKeysWithValues: (1..<all).map { ($0, "HTTP 405") }))
    #expect(try failed(at(9, 1)).rows.count == all && failed(at(9, 1)).note == nil && failed(at(9, 1)).count == all)
    try r.pass(at(10), [merge(all), merge(0)], failing: [all: "HTTP 405", 0: "HTTP 405"])
    let section = try failed(at(10, 1))
    #expect(section.rows.count == all && section.note == "The newest 100. There are more.")
    // 100 is not how many failed.
    #expect(section.count == nil)
    #expect(section.rows.contains { $0.title == "Mine 0" && $0.notes.map(clean) == ["HTTP 405", "2 passes since 8:00 AM. A later pass tries again if the rules allow it."] })
    #expect(!section.rows.contains { $0.title == "Mine 1" })
}

/// The reasons that `perform` writes for a changed state are the ones that prove nothing.
@MainActor @Test func everyInterruptionThatAPassWritesIsInTheList() async {
    var on = ConfigFields()
    (on.approve.enabled, on.merge.enabled) = (true, true)
    var (off, changed) = (on, on)
    (off.approve.enabled, off.merge.enabled, changed.approve.reviewBody) = (false, false, "x")
    var reasons: Set<String> = []
    for now in [(off, nil), (changed, nil), (on, "bad file")] as [(ConfigFields, String?)] {
        _ = await Pass.perform([.approve(theirs(1)), merge(1)], config: on, settings: { now }, off: { nil }, write: { _ in nil }) { action, _ in
            if case .skip(_, _, let reason, _) = action { reasons.insert(reason) }
            return true
        }
    }
    #expect(reasons.union(["House Rules was stopped", "House Rules was turned off"]) == Set(Pass.interruptions))
}

@Test func aFailureThatComesBackIsANewRow() throws {
    let r = try Record()
    try r.pass(at(9), [merge(1)], failing: [1: "HTTP 405"])
    try r.pass(at(10), [notMerged(1, "CI running")])
    try r.pass(at(11), [merge(1)], failing: [1: "HTTP 409"])
    let page = try r.page(at(11, 5))
    #expect(page.filter { $0.contains("Merge failed") } == [
        "- Mine 1 | Merge failed | acme/api #1 | HTTP 409 | A later pass tries again if the rules allow it. | 11:00",
        "- Mine 1 | Merge failed | acme/api #1 | HTTP 405 | No error in the pass at 10:00 AM | 09:00",
    ])
}

@Test func aReviewThatIsNotSentIsFirstInFailedAlsoWhenNoPassWantsIt() throws {
    let r = try Record()
    try r.pass(at(9), [review(20), merge(1), notMerged(2, "draft")], failing: [1: "HTTP 405"])
    for minute in 1...Events.maxTries {
        _ = try r.store.eventFailed(try #require(try r.store.eventNotices().first), error: "status 1: no bot", at: at(9, minute))
    }
    try r.pass(at(9, 10), [notReviewed(20, "review not sent after 5 tries"), merge(1), notMerged(2, "draft")], failing: [1: "HTTP 405"])
    let page = try r.sections(at(9, 11))
    #expect(text(page).prefix(5) == [
        "Failed", "- Theirs 20 | Review not sent to Checker after 5 tries | acme/web #20 · octocat | status 1: no bot | 09:05",
        "- Mine 1 | Merge failed | acme/api #1 | HTTP 405 | 2 passes since 9:00 AM. A later pass tries again if the rules allow it. | 09:10",
        "No reviews waiting for CI", "> 1 other PR skipped: 1 draft",
    ])
    // The count has both.
    #expect(page[0].count == 2)
    // The view finds the notice of Send Again by the id of the row.
    #expect(try r.store.eventNotices().map(\.id) == [page[0].rows[0].id])
    // No pass wants the PR now: the failure stays, and Send Again gives the tries back.
    try r.store.keepReviews([], sending: nil)
    let held = try r.page(at(9, 11))
    #expect(held[1] == "- Theirs 20 | Review not sent to Checker after 5 tries | acme/web #20 · octocat | status 1: no bot"
            + " | The last pass did not want this review. Send Again waits for a pass that does. | 09:05")
    #expect(!held.contains { $0.contains("Queued") })
    try r.store.resetTries(try r.store.eventNotices())
    #expect(try r.page(at(9, 11)).contains("- Theirs 20 | Not sent to Checker | acme/web #20 · octocat | 09:00"))
    try r.store.keepReviews(Set(try r.store.eventNotices().map(\.id)), sending: nil)
    #expect(try r.page(at(9, 11)).contains("- Theirs 20 | Queued for Checker | acme/web #20 · octocat | 09:00"))
}

@Test func aReviewThatIsDroppedBeforeItsFirstTrySaysThatItWasNotSent() throws {
    let r = try Record()
    try r.pass(at(9), [review(20)])
    try r.store.keepReviews([], sending: nil)
    #expect(try r.store.eventNotices().isEmpty)
    #expect(try r.page(at(9, 1)).contains("- Theirs 20 | Not sent to Checker | acme/web #20 · octocat | 09:00"))
    #expect(try r.store.history(repo: "acme/web", number: 20).map(\.status) == ["Not sent to Checker"])
    // A new commit takes the notice before the send.
    try r.pass(at(10), [review(20)])
    try r.pass(at(11), [.review(theirs(20, head: "def"), reviewer: "bot:Checker", reasons: [])])
    #expect(try r.page(at(11, 1)).filter { $0.hasPrefix("- Theirs 20") }.prefix(2) == [
        "- Theirs 20 | Queued for Checker | acme/web #20 · octocat | 11:00", "- Theirs 20 | Replaced by a newer review | acme/web #20 · octocat | 10:00",
    ])
}

// MARK: waiting

@Test func reviewsStillWaitAfterAPassThatFailed() throws {
    let r = try Record()
    try r.pass(at(9), [notReviewed(20, "CI running")])
    #expect(try r.page(at(9, 30))[0] == "Reviews waiting for CI to pass")
    #expect(try r.page(at(10, 30))[0] == "Reviews waiting for CI to pass (As of 9:00 AM)")
    try r.pass(at(9, 10), error: "gh: HTTP 502")
    #expect(try r.page(at(9, 11)).prefix(4) == [
        "Failed", "- Pass failed before any action | gh: HTTP 502 | Schedule | 09:10",
        "Reviews waiting for CI to pass (As of 9:00 AM)", "- Theirs 20 | CI running | acme/web #20 · octocat",
    ])
}

@Test func aRequestThatWasSentDoesNotWait() throws {
    let r = try Record()
    try r.pass(at(9), [.review(theirs(20), reviewer: "bot:Checker", reasons: [], requestedAt: at(8))])
    try r.store.eventSent(try #require(try r.store.pendingEvents().first), at: at(9, 1))
    try r.pass(at(9, 10), [notReviewed(20, "review sent for this request")])
    #expect(try r.page(at(9, 11)).prefix(2) == ["No reviews waiting for CI", "> 1 PR skipped: 1 sent for review"])
    // The next request waits again.
    try r.pass(at(9, 20), [notReviewed(20, "review requested; CI running")])
    #expect(try r.page(at(9, 21))[0] == "Reviews waiting for CI to pass")
}

@Test func aReviewWaitsThenIsQueuedThenIsSent() throws {
    let r = try Record()
    try r.pass(at(9), [notReviewed(20, "draft")])
    for minute in [10, 20] { try r.pass(at(9, minute), [notReviewed(20, "CI running")]) }
    #expect(try r.page(at(9, 21)).prefix(2) == ["Reviews waiting for CI to pass", "- Theirs 20 | CI running | acme/web #20 · octocat"])
    try r.pass(at(9, 30), [review(20)], trigger: .runNow)
    #expect(try r.page(at(9, 31)).prefix(3) == ["No reviews waiting for CI", "Today", "- Theirs 20 | Queued for Checker | acme/web #20 · octocat | 09:30"])
    try r.store.eventSent(try #require(try r.store.pendingEvents().first), at: at(9, 32))
    let sent = "- Theirs 20 | Sent to Checker for review | acme/web #20 · octocat | 09:30"
    #expect(try r.page(at(9, 33))[2] == sent)
    #expect(try r.store.history(repo: "acme/web", number: 20) == [
        PRHistoryEntry(at: at(9, 30) + 1, status: "Sent to Checker for review", trigger: "Run Now", passes: 1),
        PRHistoryEntry(at: at(9, 10) + 1, status: "Not reviewed: CI running", trigger: "Schedule", passes: 2),
        PRHistoryEntry(at: at(9) + 1, status: "Not reviewed: draft", trigger: "Schedule", passes: 1),
    ])
    try r.pass(at(9, 35), [notReviewed(20, "review sent for this commit and base")])
    #expect(try r.store.history(repo: "acme/web", number: 20).first?.status == "Review sent for this commit and base")
    // The next commit takes the notice of the PR; the row keeps its stamp.
    try r.pass(at(9, 40), [.review(theirs(20, head: "def"), reviewer: "bot:Checker", reasons: [])])
    #expect(try r.page(at(9, 41))[2...3] == ["- Theirs 20 | Queued for Checker | acme/web #20 · octocat | 09:40", sent])
}

@Test func aRowFromBeforeTheStampReadsTheNoticeOfItsCommit() throws {
    let r = try Record()
    try r.pass(at(9), [review(20)])
    let id = try r.pass(at(9, 10), [review(21)])
    let notices = try r.store.eventNotices().map { n in
        var n = n
        n.sentAt = n.number == 20 ? at(9, 1) : nil
        return n
    }
    let rows = ActivityFeed.rows(try r.store.actions(passID: id - 1) + r.store.actions(passID: id), dryRun: false, reviews: notices)
    #expect(rows.map(\.status?.text) == ["Sent to Checker for review", "Queued for Checker"])
}

@Test func theHistoryOfAPRHasItsNewest20ResultsAndItsErrors() throws {
    let r = try Record()
    for i in 0..<30 { try r.pass(at(1, i * 10), [notMerged(1, i % 2 == 0 ? "CI running" : "CI failing; needs approval")]) }
    try r.pass(at(8), [merge(1)], failing: [1: "HTTP 405"])
    let history = try r.store.history(repo: "acme/api", number: 1)
    #expect(history.count == 20)
    #expect(history.prefix(3).map(\.status) == ["Merge failed: HTTP 405", "Not merged: CI failing, needs approval", "Not merged: CI running"])
}

// MARK: one state on both pages

/// No default: a new state does not compile without a PR of its own.
private func stopped(by block: MergeBlock) -> PullRequest {
    var p = mine(1)
    p.labels = ["ready"]
    switch block {
    case .draft: p.isDraft = true
    case .base(let base): p.base = base
    case .stagingPaused: p.base = "staging"
    case .ciFailing: p.rollupState = "FAILURE"
    case .ciRunning: p.rollupState = "PENDING"
    case .noChecks: p.rollupState = nil
    case .notApproved(let decision): p.reviewDecision = decision
    case .mergeState(let state): p.mergeStateStatus = state
    case .unresolvedThreads(let n): p.unresolvedThreads = n
    case .missingLabel: p.labels = []
    case .missingBaseLabel(_, let base): p.base = base
    case .unknownMethod(let method): p.defaultMergeMethod = method
    }
    return p
}

@Test func aStateHasOneLookOnBothPages() throws {
    var c = ConfigFields()
    c.merge.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging"), MergeBranch(base: "main", label: "go")]
    (c.merge.stagingPaused, c.merge.requireLabel) = (true, "ready")
    let given = MergeCheck.allCases.map { $0.blocks(for: c.merge) }
    #expect(given.allSatisfy { !$0.isEmpty })
    for block in given.flatMap(\.self) + [.notApproved("REVIEW_REQUIRED"), .mergeState("HAS_HOOKS")] {
        let pr = stopped(by: block), r = try Record()
        try #require(MergeRules.blocks(pr, settings: c.merge) == [block])
        let mine = try #require(PRList.myPRs([pr], config: c).first?.rows.first)
        try r.pass(at(9), [notMerged(1, block.text)] + (block.check == .ci ? [notReviewed(2, block.text)] : []))
        let waiting = try r.sections(at(9, 1))[0], skip = try #require(waiting.folds.first?.folds.first?.rows.first)
        #expect([Chip(mine.mark.name, tone: mine.mark.tone)] == skip.words, "\(block)")
        // A draft says its CI state.
        if block != .draft { #expect(mine.words == skip.words, "\(block)") }
        if block.check == .ci {
            let row = try #require(waiting.rows.first)
            #expect(row.mark == mine.mark && row.words == mine.words, "\(block)")
        }
    }
}

// MARK: other PRs

@Test func theOtherPRsAddUpAndStartWithWhoMustAct() throws {
    let r = try Record()
    let reasons = ["draft", "draft", "draft", "needs approval", "needs approval", "no Auto Merge into main; needs approval", "no Auto Merge into release",
                   "merge conflicts; needs approval", "changes requested", "2 unresolved review threads", "1 unresolved review thread",
                   "House Rules was stopped", "a reason of tomorrow"]
    let mine = reasons.enumerated().map { notMerged($0.offset, $0.element) }
    let skips = mine + [notReviewed(50, "CI running"), notReviewed(51, "review sent for this commit and base"),
                        .skip(url: URL(string: "https://github.com/acme/api/pull/0")!, who: "hubot", reason: "your own PR", title: "Mine 0")]
    try r.pass(at(9), skips)
    let section = try r.sections(at(9, 1))[0], fold = try #require(section.folds.first)
    #expect(text(fold) == "14 other PRs skipped: 1 with merge conflicts, 2 with unresolved threads, 1 has changes requested, 3 drafts, "
            + "2 into other bases, 2 need approval, 1 with \"a reason of tomorrow\", 1 with \"Automation was stopped\", 1 sent for review")
    // One of the 16 skips waits for CI, and one is the second skip of a PR.
    #expect(section.rows.count == 1 && fold.counts.map(\.number).reduce(0, +) == 14 && fold.folds.map(\.rows.count) == fold.counts.map(\.number))
    #expect(fold.folds.first { $0.label == "Into other bases" }?.rows.map(text)
            == ["Mine 5 | No Auto Merge into main | Needs approval | acme/api #5", "Mine 6 | No Auto Merge into release | acme/api #6"])
    let ids = try r.sections(at(9, 1)).flatMap { $0.rows + $0.folds.flatMap { $0.rows + $0.folds.flatMap(\.rows) } }.map(\.id)
    #expect(Set(ids).count == ids.count)
}

// MARK: new, days, restart

@Test func newRowsLeaveTheirDay() throws {
    let r = try Record()
    try r.pass(at(20, day: -1), [merge(1)])
    try r.pass(at(22, day: -1), [merge(2)])
    try r.pass(at(9), [merge(3)])
    try r.pass(at(10), [merge(4)])
    #expect(try r.page(at(10, 5), visit: at(9, 30)).dropFirst() == [
        "New since you looked at 9:30 AM", "- Mine 4 | Merged | acme/api #4 | 10:00",
        "Earlier today", "- Mine 3 | Merged | acme/api #3 | 09:00", "> 2 passes today",
        "Yesterday", "- Mine 2 | Merged | acme/api #2 | 22:00", "- Mine 1 | Merged | acme/api #1 | 20:00", "> 2 passes",
    ])
    // A row of another day has its age, because a time alone reads as today.
    #expect(try r.page(at(10, 5), visit: at(21, day: -1)).dropFirst().prefix(4) == [
        "New since you looked yesterday at 9:00 PM", "- Mine 4 | Merged | acme/api #4 | 10:00", "- Mine 3 | Merged | acme/api #3 | 09:00",
        "- Mine 2 | Merged | acme/api #2 | age",
    ])
    // No saved visit, or nothing since: no group.
    for visit in [nil, at(10, 1)] { #expect(try !r.page(at(10, 5), visit: visit).contains { $0.hasPrefix("New") || $0.hasPrefix("Earlier") }) }
    // An open failure is only in Failed.
    try r.pass(at(11), [merge(5)], failing: [5: "HTTP 405"])
    #expect(try r.page(at(11, 5), visit: at(9, 30)).filter { $0.contains("Mine 5") }.count == 1)
}

@Test func afterMidnightTheDaysMoveAndAnOpenFailureStays() throws {
    let r = try Record()
    try r.pass(at(8, day: -20), [merge(9)], failing: [9: "HTTP 409"])
    try r.pass(at(9, day: -20), [notMerged(9, "draft")])
    try r.pass(at(8, day: -5), [merge(1)])
    try r.pass(at(23, 50), [merge(2), merge(3)], failing: [2: "HTTP 405"])
    #expect(try r.page(at(23, 55)) == [
        "Failed", "- Mine 2 | Merge failed | acme/api #2 | HTTP 405 | A later pass tries again if the rules allow it. | 23:50",
        "No reviews waiting for CI", "Today", "- Mine 3 | Merged | acme/api #3 | 23:50", "> 1 pass",
        "Friday", "- Mine 1 | Merged | acme/api #1 | 08:00", "> 1 pass",
    ])
    #expect(try r.page(at(0, 5, day: 1)) == [
        "Failed", "- Mine 2 | Merge failed | acme/api #2 | HTTP 405 | A later pass tries again if the rules allow it. | age",
        "No reviews waiting for CI", "Yesterday", "- Mine 3 | Merged | acme/api #3 | 23:50", "> 1 pass",
        "Friday", "- Mine 1 | Merged | acme/api #1 | 08:00", "> 1 pass",
    ])
    // Every day is out of the 7; the failure has no day limit.
    #expect(try r.page(at(0, 5, day: 9)) == [
        "Failed", "- Mine 2 | Merge failed | acme/api #2 | HTTP 405 | A later pass tries again if the rules allow it. | age", "No reviews waiting for CI (As of December 9 at 11:50 PM)",
    ])
}

@Test func aRestartShowsTheSamePage() throws {
    let r = try Record()
    try r.pass(at(9), [review(20), merge(1), notMerged(2, "draft")], failing: [1: "HTTP 405"])
    try r.store.eventSent(try #require(try r.store.pendingEvents().first), at: at(9, 1))
    try r.pass(at(9, 10), error: "gh: HTTP 502")
    let before = try r.sections(at(9, 15), visit: at(8))
    r.store = try ActionStore(path: r.path)
    #expect(try r.sections(at(9, 15), visit: at(8)) == before && before.count == 4)
}

@Test func dryRunsHaveOnlyTheirDays() throws {
    let r = try Record()
    try r.pass(at(8), [merge(9)], failing: [9: "HTTP 405"])
    try r.pass(at(9), [merge(1), review(20), .approve(theirs(21)), notReviewed(22, "CI running")], trigger: .dryRun)
    try r.pass(at(10), error: "gh: HTTP 502", trigger: .dryRun)
    let shown = try r.pass(at(11), [merge(1)], trigger: .dryRun)
    #expect(text(try r.sections(at(12), visit: nil, dryRun: true, hiding: shown)) == [
        "Today", "- Pass failed before any action | gh: HTTP 502 | 10:00", "- Theirs 21 | Would approve | acme/web #21 · octocat | 09:00",
        "- Theirs 20 | Would ask Checker to review | acme/web #20 · octocat | 09:00", "- Mine 1 | Would merge | acme/api #1 | 09:00", "> 2 dry runs",
    ])
    #expect(try !r.page(at(12)).contains { $0.contains("Would") })
}

@Test func searchReachesClosedFoldsAndEachText() throws {
    let r = try Record()
    try r.pass(at(8), [review(20, ["changes db/1.sql"])], trigger: .runNow)
    try r.pass(at(9), [notMerged(1, "merge conflicts; needs approval"), notMerged(2, "draft"), notReviewed(21, "CI running")])
    let page = try r.sections(at(9, 1))
    func found(_ query: String) -> [String] {
        PRSection.search(page, query).flatMap { s in [s.title] + s.rows.map(\.title) + s.folds.flatMap { $0.folds.flatMap { [clean($0.label)] + $0.rows.map(\.title) } } }
    }
    #expect(found("needs approval") == ["Reviews waiting for CI to pass", "Merge conflicts", "Mine 1"])
    #expect(found("db/1.sql") == ["Today", "Theirs 20"] && found("queued for checker") == ["Today", "Theirs 20"])
    #expect(found("run now") == ["Today", "8:00 AM · Run Now"])
    #expect(found("no such text").isEmpty)
    // A title with nothing under it is not a match.
    let empty = try Record()
    try empty.pass(at(9))
    #expect(try PRSection.search(empty.sections(at(9, 1)), "x").isEmpty)
}

@Test func searchFindsThePRsThatEarlierPassesSkipped() throws {
    let r = try Record()
    try r.pass(at(8, day: -8), [notMerged(7, "changes requested")])
    try r.pass(at(8, day: -1), [notMerged(1, "changes requested; needs approval"), notReviewed(30, "draft")])
    try r.pass(at(8), [notMerged(1, "changes requested; CI failing"), notMerged(2, "changes requested")])
    try r.pass(at(8, 30), [notMerged(5, "changes requested")], trigger: .dryRun)
    try r.pass(at(9), [notMerged(1, "draft"), notMerged(2, "changes requested"), notMerged(3, "title has \"50%_a\\b\"")])
    func found(_ query: String, dryRun: Bool = false) throws -> [String] {
        let now = at(9, 5), since = ActivityFeed.start(now: now, calendar: utc)
        let rows = ActivityFeed.earlier(try r.store.skips(matching: query, since: since, dryRun: dryRun), now: now, calendar: utc)
        return text(ActivityFeed.search(try r.sections(now, dryRun: dryRun), query, earlier: rows, dryRun: dryRun))
    }
    // The newest skip that has the text, one time for each PR, and only a PR that the page does not show.
    #expect(try found("changes REQUESTED") == [
        "Skipped in the last pass", "- Mine 2 | Changes requested | acme/api #2",
        "Skipped in earlier passes", "- Mine 1 | Changes requested | CI failing | acme/api #1 | 08:00",
    ])
    for query in ["Theirs 30", "octocat", "acme/web #30", "#30"] {
        #expect(try found(query) == ["Skipped in earlier passes", "- Theirs 30 | Draft | acme/web #30 · octocat | age"], "\(query)")
    }
    #expect(try found("changes requested", dryRun: true) == ["Skipped in dry runs", "- Mine 5 | Changes requested | acme/api #5 | 08:30"])
    // A percent sign, an underscore and a backslash are only themselves.
    #expect(try r.store.skips(matching: "50%_a\\b", since: at(0), dryRun: false).map(\.number) == [3])
    for query in ["%", "_", "\\"] { #expect(try r.store.skips(matching: query, since: at(0), dryRun: false).map(\.number) == [3], "\(query)") }
}
