import Foundation
import SQLite3
import Testing
@testable import AutoGitCore

/// A path in a new temp folder; the caller removes the folder.
private func tempDB() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "auto-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: "auto-git.sqlite")
}

private extension ActionStore {
    /// The newest passes first.
    func passes(limit: Int, dryRun: Bool? = nil) throws -> [PassSummary] {
        try summaries(where: dryRun.map { "dry_run = \($0 ? 1 : 0)" } ?? "1", limit: limit)
    }
}

/// Runs SQL on a second connection, as an older app or another reader would. Returns each row as "a|b|c".
@discardableResult
private func sql(_ path: URL, _ text: String) throws -> [String] {
    var db: OpaquePointer?
    guard sqlite3_open(path.path, &db) == SQLITE_OK else { throw ActionStoreError(message: "cannot open \(path.path)") }
    defer { sqlite3_close(db) }
    var rows: [String] = []
    try text.withCString { start in
        var tail: UnsafePointer<CChar>? = start
        while let next = tail, next.pointee != 0 {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, next, -1, &s, &tail) == SQLITE_OK else {
                throw ActionStoreError(message: String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(s) }
            while true {
                let rc = sqlite3_step(s)
                if rc == SQLITE_DONE || s == nil { break }
                guard rc == SQLITE_ROW else { throw ActionStoreError(message: String(cString: sqlite3_errmsg(db))) }
                rows.append((0..<sqlite3_column_count(s)).map { i in
                    sqlite3_column_text(s, i).map { String(cString: $0) } ?? "NULL"
                }.joined(separator: "|"))
            }
        }
    }
    return rows
}

private let t0 = Date(timeIntervalSince1970: 1796637600)  // 2026-12-07T10:00:00Z
private let day: TimeInterval = 86_400

private func candidate(_ number: Int) -> ApproveCandidate {
    ApproveCandidate(number: number, url: URL(string: "https://github.com/acme/api/pull/\(number)")!, repo: "acme/api",
                     author: "alice", isDraft: false, base: "dev", rollupState: nil, title: "Add audit log export")
}

private let skip = Pass.Action.skip(url: URL(string: "https://github.com/acme/web/pull/9")!, who: "bob", reason: "draft",
                                    title: "Fix typo in onboarding copy")

private func mine(_ repo: String, _ number: Int, updated: Date, rollup: String? = "PENDING", approvals: Int = 0) -> PullRequest {
    PullRequest(repo: repo, number: number, title: "ABC-1 Add a thing", url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                base: "dev", isDraft: false, updatedAt: updated, reviewDecision: "REVIEW_REQUIRED", approvals: approvals,
                rollupState: rollup, linearKeys: ["ABC-1"], headOid: "abc123", mergeStateStatus: "BLOCKED",
                unresolvedThreads: 1, labels: ["ready", "small"], defaultMergeMethod: "SQUASH")
}

@Test func migrationMovesVersion1RowsIntoPasses() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    // The version 1 file: ISO text times, user_version 0, WAL. The app dry run and the CLI row share a start.
    try sql(path, """
        PRAGMA journal_mode=WAL;
        CREATE TABLE actions(
            id INTEGER PRIMARY KEY, at TEXT NOT NULL, pass_started TEXT NOT NULL, kind TEXT NOT NULL,
            repo TEXT, number INTEGER, url TEXT, ok INTEGER NOT NULL, detail TEXT NOT NULL,
            dry_run INTEGER NOT NULL, source TEXT NOT NULL);
        INSERT INTO actions(at, pass_started, kind, repo, number, url, ok, detail, dry_run, source) VALUES
            ('2026-12-07T10:00:02Z', '2026-12-07T10:00:00Z', 'approve', 'acme/api', 7, 'https://github.com/acme/api/pull/7',
             1, 'approved https://github.com/acme/api/pull/7 (alice)', 0, 'app'),
            ('2026-12-07T10:00:05Z', '2026-12-07T10:00:00Z', 'skip', 'acme/web', 9, 'https://github.com/acme/web/pull/9',
             1, 'skip https://github.com/acme/web/pull/9 (bob): draft', 0, 'app'),
            ('2026-12-07T10:10:03Z', '2026-12-07T10:10:00Z', 'approve', 'acme/api', 8, 'https://github.com/acme/api/pull/8',
             0, 'status 1: HTTP 422', 0, 'app'),
            ('2026-12-07T10:15:00Z', '2026-12-07T10:15:00Z', 'approve', 'acme/api', 7, 'https://github.com/acme/api/pull/7',
             1, 'would approve https://github.com/acme/api/pull/7 (alice)', 1, 'app'),
            ('2026-12-07T10:15:01Z', '2026-12-07T10:15:00Z', 'skip', 'acme/web', 9, 'https://github.com/acme/web/pull/9',
             1, 'skip https://github.com/acme/web/pull/9 (bob): draft', 1, 'cli'),
            ('2026-12-07T10:20:00Z', '2026-12-07T10:20:00Z', 'error', NULL, NULL, NULL, 0, 'not signed in', 0, 'app');
        """)

    let store = try ActionStore(path: path)
    #expect(store.movedAside == nil)
    let at = { (minute: Double, second: Double) in t0.addingTimeInterval(minute * 60 + second) }
    let pass = { (id: Int64, start: Double, end: Double, source: PassSource, dry: Bool, counts: [PassSummary.Kind: Int]) in
        PassSummary(id: id, started: at(start, 0), finished: at(start, end), source: source, trigger: nil, dryRun: dry,
                    error: nil, counts: counts)
    }
    #expect(try store.passes(limit: 10) == [
        pass(5, 20, 0, .app, false, [.error: 1]),
        pass(4, 15, 1, .cli, true, [.skip: 1]),
        pass(3, 15, 0, .app, true, [.wouldApprove: 1]),
        pass(2, 10, 3, .app, false, [.error: 1]),
        pass(1, 0, 5, .app, false, [.approved: 1, .skip: 1]),
    ])
    #expect(try store.actions(passID: 1) == [
        ActionRecord(passID: 1, at: at(0, 2), kind: .approve, repo: "acme/api", number: 7, headSHA: nil, ok: true,
                     detail: "approved https://github.com/acme/api/pull/7 (alice)", data: nil),
        ActionRecord(passID: 1, at: at(0, 5), kind: .skip, repo: "acme/web", number: 9, headSHA: nil, ok: true,
                     detail: "skip https://github.com/acme/web/pull/9 (bob): draft", data: nil),
    ])
    #expect(try store.actions(passID: 1).first?.url == URL(string: "https://github.com/acme/api/pull/7"))
    // The pass-level error stays an action row with no PR.
    #expect(try store.actions(passID: 5).map { "\($0.kind) \($0.repo ?? "nil") \($0.detail)" } == ["error nil not signed in"])
    #expect(try store.lastLivePass()?.id == 5)

    #expect(try sql(path, "SELECT started_at, typeof(started_at) FROM passes WHERE id = 1") == ["1796637600|integer"])
    #expect(try sql(path, "SELECT DISTINCT typeof(at) FROM actions") == ["integer"])
    #expect(try sql(path, "PRAGMA user_version") == ["5"])
    #expect(try sql(path, "PRAGMA auto_vacuum") == ["2"])
    // A second open finds the last version and runs no migration.
    #expect(try ActionStore(path: path).passes(limit: 10).count == 5)
}

@Test func fileFromANewerAppDoesNotOpen() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    try sql(path, "CREATE TABLE future(x); PRAGMA user_version = 6")

    let error = try #require(throws: ActionStoreError.self) { try ActionStore(path: path) }
    #expect(error.message.contains("schema version 6"))
    #expect(error.message.contains("up to version 5"))
    // The file stays as it was: not migrated, not moved aside.
    #expect(try sql(path, "PRAGMA user_version") == ["6"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: path.deletingLastPathComponent().path).sorted()
            == ["auto-git.sqlite"])
}

@Test func damagedFileIsMovedAsideAndANewOneOpens() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let junk = Data(repeating: 0x41, count: 4096)
    try junk.write(to: path)
    try Data("old wal".utf8).write(to: URL(filePath: path.path + "-wal"))

    let store = try ActionStore(path: path, now: t0)
    let moved = try #require(store.movedAside)
    #expect(moved.path == path.path + ".corrupt-1796637600")
    #expect(try Data(contentsOf: moved) == junk)
    // SQLite empties an invalid WAL when it opens the file; the WAL and shared-memory files move with it.
    #expect(FileManager.default.fileExists(atPath: moved.path + "-wal"))
    #expect(FileManager.default.fileExists(atPath: moved.path + "-shm"))
    _ = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
    // The new file: the last version, WAL, and incremental auto-vacuum from before its first table.
    #expect(try sql(path, "PRAGMA user_version") == ["5"])
    #expect(try sql(path, "PRAGMA journal_mode") == ["wal"])
    #expect(try sql(path, "PRAGMA auto_vacuum") == ["2"])
}

@Test func lastLivePassIgnoresDryRunsAndEmptyPasses() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    #expect(try store.lastLivePass() == nil)
    #expect(try store.lastLivePassStart() == nil)

    let merge = Pass.Action.merge(mine("acme/api", 3, updated: t0), arguments: [])
    let live = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
    let plan: [(Pass.Action, String?)] = [(.approve(candidate(7)), nil), (merge, nil), (skip, nil), (skip, nil),
                                          (.approve(candidate(8)), "status 1: HTTP 422")]
    let records = plan.map { action, error in
        action.record(passID: live, error: error, at: t0.addingTimeInterval(1), dryRun: false)
    }
    for r in records { try store.insert(r) }
    try store.finishPass(live, at: t0.addingTimeInterval(2), error: nil)
    #expect(try store.actions(passID: live) == records)
    #expect(records[0].detail == "approved https://github.com/acme/api/pull/7 (alice)")
    #expect(records[1].headSHA == "abc123")
    #expect(records[2].repo == "acme/web" && records[2].number == 9)
    #expect(records[4].ok == false && records[4].detail == "status 1: HTTP 422")
    // Activity reads the PR facts back from `data`.
    #expect(try store.actions(passID: live).map(\.info) == [
        ActionInfo(title: "Add audit log export", author: "alice"), ActionInfo(title: "ABC-1 Add a thing"),
        ActionInfo(title: "Fix typo in onboarding copy", author: "bob", reason: "draft"),
        ActionInfo(title: "Fix typo in onboarding copy", author: "bob", reason: "draft"),
        ActionInfo(title: "Add audit log export", author: "alice"),
    ])

    // A later live pass that found nothing, and a later dry run.
    let empty = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0.addingTimeInterval(600))
    try store.finishPass(empty, at: t0.addingTimeInterval(601), error: nil)
    let dry = try store.beginPass(source: .app, trigger: .dryRun, dryRun: true, at: t0.addingTimeInterval(900))
    try store.insert(Pass.Action.approve(candidate(7)).record(passID: dry, error: nil, at: t0.addingTimeInterval(901), dryRun: true))

    let last = try #require(try store.lastLivePass())
    #expect(last.id == live && last.started == t0 && last.finished == t0.addingTimeInterval(2) && last.trigger == .schedule)
    #expect(last.countsText == "1 approved, 1 merged, 2 skipped, 1 error")
    #expect(try store.lastLivePassStart() == t0.addingTimeInterval(600))
    #expect(try store.passes(limit: 10, dryRun: true).map(\.id) == [dry])
    #expect(try store.passes(limit: 10, dryRun: false).map(\.id) == [empty, live])

    // A live pass that failed before any action is the last one, with one error.
    let failed = try store.beginPass(source: .app, trigger: .runNow, dryRun: false, at: t0.addingTimeInterval(1200))
    try store.finishPass(failed, at: t0.addingTimeInterval(1201), error: "not signed in")
    let failedSummary = try #require(try store.lastLivePass())
    #expect(failedSummary.id == failed && failedSummary.error == "not signed in" && failedSummary.countsText == "1 error")
}

@Test func savePRsRecordsChangesButNotTheFirstSight() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    let a = mine("acme/api", 1, updated: t0.addingTimeInterval(60))
    let b = mine("acme/web", 2, updated: t0)
    let (t1, t2, t3, t4) = (t0.addingTimeInterval(300), t0.addingTimeInterval(600), t0.addingTimeInterval(900), t0.addingTimeInterval(1200))

    #expect(try store.savePRs([b, a], at: t1).isEmpty)
    #expect(try store.openPRs() == [a, b])
    #expect(try store.lastPRSave() == t1)

    var a2 = a
    a2.rollupState = "FAILURE"
    a2.approvals = 2
    #expect(try store.savePRs([a2], at: t2) == [
        PREvent(repo: "acme/api", number: 1, at: t2, field: .ci, old: "PENDING", new: "FAILURE"),
        PREvent(repo: "acme/api", number: 1, at: t2, field: .approvals, old: "0", new: "2"),
        PREvent(repo: "acme/web", number: 2, at: t2, field: .state, old: "open", new: "left"),
    ])
    #expect(try store.openPRs() == [a2])

    // The app merged a. A fetch that started before the merge still lists it: a stays merged, with no reopen.
    try store.markMerged(repo: "acme/api", number: 1, at: t3)
    #expect(try store.savePRs([a2], at: t3).isEmpty)
    #expect(try store.openPRs().isEmpty)
    // The next fetch no longer lists it, and it does not become left.
    #expect(try store.savePRs([], at: t3).isEmpty)
    // b opens again.
    #expect(try store.savePRs([b], at: t4) == [PREvent(repo: "acme/web", number: 2, at: t4, field: .state, old: "left", new: "open")])

    #expect(try sql(path, "SELECT repo, number, field, old, new FROM pr_events ORDER BY id") == [
        "acme/api|1|ci|PENDING|FAILURE", "acme/api|1|approvals|0|2", "acme/web|2|state|open|left",
        "acme/api|1|state|open|merged", "acme/web|2|state|left|open",
    ])
    #expect(try sql(path, "SELECT repo, state, first_seen, last_seen, left_at FROM pull_requests ORDER BY repo") == [
        "acme/api|merged|\(Int(t1.timeIntervalSince1970))|\(Int(t2.timeIntervalSince1970))|\(Int(t3.timeIntervalSince1970))",
        "acme/web|open|\(Int(t1.timeIntervalSince1970))|\(Int(t4.timeIntervalSince1970))|NULL",
    ])
}

@Test func pruneDeletesOldDryRunsAndSkipsButKeepsApprovals() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    let pass = { (dry: Bool, daysAgo: Double, actions: [Pass.Action]) throws -> Int64 in
        let at = t0.addingTimeInterval(-daysAgo * day)
        let id = try store.beginPass(source: .app, trigger: dry ? .dryRun : .schedule, dryRun: dry, at: at)
        for a in actions { try store.insert(a.record(passID: id, error: nil, at: at, dryRun: dry)) }
        return id
    }
    _ = try pass(true, 8, [.approve(candidate(7))])
    let newDry = try pass(true, 6, [.approve(candidate(7))])
    let oldLive = try pass(false, 31, [.approve(candidate(7)), skip])
    let newLive = try pass(false, 29, [skip])

    try store.prune(now: t0)
    #expect(try store.passes(limit: 10).map(\.id) == [newDry, newLive, oldLive])
    #expect(try store.actions(passID: oldLive).map(\.kind) == [.approve])
    #expect(try store.actions(passID: newLive).map(\.kind) == [.skip])
    // The old dry run's action went with its pass.
    #expect(try sql(path, "SELECT count(*) FROM actions") == ["3"])
}

private func merged(_ repo: String, _ number: Int, daysAgo: Double, title: String = "Add a thing") -> MergedPR {
    let at = t0.addingTimeInterval(-daysAgo * day)
    return MergedPR(repo: repo, number: number, title: title, url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                    createdAt: at.addingTimeInterval(-3600), mergedAt: at)
}

@Test func migrationFromVersion2KeepsRowsAndAddsMergedTables() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    // A version 2 file, as the app before the Merged page left it, with one pass.
    try sql(path, ActionStore.migrations[0] + ";\n" + ActionStore.migrations[1] + """

        INSERT INTO passes(started_at, source, trigger, dry_run) VALUES(1796637600, 'app', 'schedule', 0);
        PRAGMA user_version = 2;
        """)

    let store = try ActionStore(path: path)
    #expect(try sql(path, "PRAGMA user_version") == ["5"])
    #expect(try store.passes(limit: 10).map(\.started) == [t0])
    #expect(try store.mergedSpan() == nil)
    #expect(try store.mergedPRs(from: .distantPast, to: .distantFuture).isEmpty)
}

@Test func saveMergedIsIdempotentAndGrowsTheSpan() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    let a = merged("acme/api", 1, daysAgo: 10), b = merged("acme/web", 2, daysAgo: 2)

    try store.saveMerged([a, b], covering: DateInterval(start: t0.addingTimeInterval(-30 * day), end: t0), at: t0)
    // The same fetch again, with a renamed PR: one row each, the new title.
    var a2 = a
    a2.title = "Add a better thing"
    try store.saveMerged([b, a2], covering: DateInterval(start: t0.addingTimeInterval(-30 * day), end: t0), at: t0)
    #expect(try store.mergedPRs(from: .distantPast, to: .distantFuture) == [a2, b])
    #expect(try sql(path, "SELECT count(*) FROM merged_prs") == ["2"])

    // An older span, then a recent one: the stored span grows on both sides and reads by range.
    let old = merged("acme/api", 3, daysAgo: 60)
    try store.saveMerged([old], covering: DateInterval(start: t0.addingTimeInterval(-90 * day), end: t0.addingTimeInterval(-30 * day)),
                         at: t0.addingTimeInterval(60))
    #expect(try store.mergedSpan() == MergedSpan(since: t0.addingTimeInterval(-90 * day), until: t0, fetchedAt: t0.addingTimeInterval(60)))
    try store.saveMerged([], covering: DateInterval(start: t0.addingTimeInterval(-day), end: t0.addingTimeInterval(3600)),
                         at: t0.addingTimeInterval(3600))
    #expect(try store.mergedSpan()?.since == t0.addingTimeInterval(-90 * day))
    #expect(try store.mergedSpan()?.until == t0.addingTimeInterval(3600))
    #expect(try store.mergedPRs(from: t0.addingTimeInterval(-30 * day), to: t0) == [a2, b])

    // The launch prune drops merges older than 400 days, and the span starts at that day.
    try store.saveMerged([merged("acme/api", 4, daysAgo: 401)],
                         covering: DateInterval(start: t0.addingTimeInterval(-402 * day), end: t0.addingTimeInterval(-90 * day)), at: t0)
    try store.prune(now: t0)
    #expect(try store.mergedPRs(from: .distantPast, to: .distantFuture).map(\.number) == [3, 1, 2])
    #expect(try store.mergedSpan()?.since == t0.addingTimeInterval(-400 * day))
}

@Test func manualPassDoesNotMoveTheScheduleOrTheMenuSummary() throws {
    let s = try ActionStore(path: FileManager.default.temporaryDirectory.appending(path: "manual-\(UUID()).sqlite"))
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let live = try s.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
    try s.finishPass(live, at: t0.addingTimeInterval(3), error: "gh failed")
    let manual = try s.beginPass(source: .app, trigger: .manual, dryRun: false, at: t0.addingTimeInterval(60))
    try s.insert(ActionRecord(passID: manual, at: t0.addingTimeInterval(61), kind: .close, repo: "acme/api", number: 1, headSHA: nil,
                              ok: true, detail: "closed", data: nil))
    try s.finishPass(manual, at: t0.addingTimeInterval(62), error: nil)
    #expect(try s.lastLivePassStart() == t0)
    #expect(try s.lastLivePass()?.id == live)
    #expect(try s.passes(limit: 10).first?.countsText == "1 closed")
}

@Test func aReviewKeepsItsReasonsAndReviewerInTheRecord() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    let id = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
    let action = Pass.Action.review(candidate(7), reviewer: "bot:Checker", reasons: ["changes db/1.sql", "changes db/2.sql"])
    try store.insert(action.record(passID: id, error: nil, at: t0, dryRun: false))
    let row = try #require(store.actions(passID: id).first)
    #expect(row.kind == .review && row.ok && row.repo == "acme/api" && row.number == 7)
    #expect(row.info == ActionInfo(title: "Add audit log export", author: "alice", reason: "changes db/1.sql; changes db/2.sql",
                                   reviewer: "bot:Checker"))
    #expect(try store.passes(limit: 1).first?.countsText == "1 queued for review")
}

/// A Rounds from before the reviewer reads the same file: it knows neither the kind `review` nor a null merge method.
@Test func anOlderRoundsCanReadTheRowsOfAReview() throws {
    let path = try tempDB()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let store = try ActionStore(path: path)
    let id = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
    try store.insert(Pass.Action.review(candidate(7), reviewer: "bot:Checker", reasons: []).record(passID: id, error: nil, at: t0, dryRun: false))
    try store.insert(Pass.Action.skip(url: candidate(8).url, who: "alice", reason: "draft", title: "x").record(passID: id, error: nil, at: t0, dryRun: false))
    try store.apply(Events.review(candidate(7), reviewer: "bot:Checker", reasons: [], config: ConfigFields(), at: t0), at: t0)

    #expect(try sql(path, "PRAGMA user_version") == ["5"])
    #expect(try sql(path, "SELECT DISTINCT kind FROM actions") == ["skip"])
    let payload = "SELECT kind, json_extract(payload, '$.kind'), json_type(payload, '$.merge_method') FROM event_states"
    #expect(try sql(path, payload) == ["review|test|text"])
    let notice = try #require(try store.pendingEvents().first)
    #expect(notice.payload.kind == .review && notice.payload.mergeMethod == nil)
    _ = try store.eventFailed(notice, payload: notice.payload, error: "x", at: t0)
    #expect(try sql(path, payload) == ["review|test|text"])
    #expect(try store.eventNotices().first?.payload == notice.payload)
    try store.eventSent(try #require(try store.pendingEvents().first), payload: notice.payload, at: t0)
    #expect(try sql(path, payload) == ["review|test|text"])

    // Only the skip has an age limit.
    try store.prune(now: t0.addingTimeInterval(31 * 86_400))
    #expect(try store.actions(passID: id).map(\.kind) == [.review])
    #expect(try store.lastLivePass()?.countsText == "1 queued for review")
}
