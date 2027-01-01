import Foundation
import SQLite3

/// Who ran a pass. Only the app writes the store now; `cli` and `backfill` come from version 1 rows.
public enum PassSource: String, Sendable { case app, cli, backfill }

/// What started a pass; nil on rows from version 1.
/// `manual`: a merge or close that the user asked for in My PRs (PRS-8); it is not a pass of the functions.
public enum PassTrigger: String, Sendable { case schedule, runNow = "run_now", dryRun = "dry_run", manual }

/// One action of a pass, as one row of the `actions` table.
public struct ActionRecord: Equatable, Sendable {
    public enum Kind: String, Sendable { case approve, review, merge, close, skip, error }

    public var passID: Int64
    public var at: Date
    public var kind: Kind
    /// Nil for a pass-level error from version 1.
    public var repo: String?
    public var number: Int?
    /// The commit acted on, when known.
    public var headSHA: String?
    public var ok: Bool
    /// The log line, or the error text.
    public var detail: String
    /// `ActionInfo` as JSON; nil when none.
    public var data: String?

    public var url: URL? {
        guard let repo, let number else { return nil }
        return URL(string: "https://github.com/\(repo)/pull/\(number)")
    }

    func isSamePR(_ other: ActionRecord) -> Bool { repo == other.repo && number == other.number }

    /// The PR facts in `data`; nil on rows written before passes stored them.
    public var info: ActionInfo? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return data.flatMap { try? decoder.decode(ActionInfo.self, from: Data($0.utf8)) }
    }

    public init(passID: Int64, at: Date, kind: Kind, repo: String?, number: Int?, headSHA: String?,
                ok: Bool, detail: String, data: String?) {
        self.passID = passID
        self.at = at
        self.kind = kind
        self.repo = repo
        self.number = number
        self.headSHA = headSHA
        self.ok = ok
        self.detail = detail
        self.data = data
    }
}

/// The PR facts of a row, as JSON in `actions.data`, so Activity can show the row without GitHub.
public struct ActionInfo: Codable, Equatable, Sendable {
    public var title: String
    /// The PR's author; nil on the user's own PRs (merge rows and merge skips).
    public var author: String?
    /// Why a skip skipped, or what a review tells the reviewer; nil on other rows.
    public var reason: String?
    /// Who was asked; nil on rows that are not a review.
    public var reviewer: String?
    /// When the review went to the reviewer (`eventSent`); nil before that, and on rows from before this key.
    public var sentAt: Date?

    public init(title: String, author: String? = nil, reason: String? = nil, reviewer: String? = nil) {
        self.title = title
        self.author = author
        self.reason = reason
        self.reviewer = reviewer
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }
}

extension Pass.Action {
    /// The row for this action. `error` is the failed write's text; nil means it succeeded (or a dry run).
    public func record(passID: Int64, error: String?, at: Date, dryRun: Bool) -> ActionRecord {
        let (kind, repo, number, sha, info): (ActionRecord.Kind, String?, Int?, String?, ActionInfo) = switch self {
        case .approve(let pr): (.approve, pr.repo, pr.number, pr.headOid, ActionInfo(title: pr.title, author: pr.author))
        case .review(let pr, let reviewer, let reasons, _):
            (.review, pr.repo, pr.number, pr.headOid,
             ActionInfo(title: pr.title, author: pr.author, reason: reasons.isEmpty ? nil : reasons.joined(separator: Chip.separator),
                        reviewer: reviewer))
        case .merge(let pr, _): (.merge, pr.repo, pr.number, pr.headOid, ActionInfo(title: pr.title))
        case .close(let pr): (.close, pr.repo, pr.number, pr.headOid, ActionInfo(title: pr.title))
        case .skip(let url, let who, let reason, let title):
            (.skip, pullRef(url).repo, pullRef(url).number, nil, ActionInfo(title: title, author: who == "merge" ? nil : who, reason: reason))
        }
        return ActionRecord(passID: passID, at: at, kind: kind, repo: repo, number: number, headSHA: sha,
                            ok: error == nil, detail: error ?? line(done: !dryRun), data: info.json)
    }
}

/// The repo and number of a PR URL: github.com/<owner>/<repo>/pull/<n>.
public func pullRef(_ url: URL) -> (repo: String?, number: Int?) {
    (url.pathComponents.count >= 5 ? url.pathComponents[1...2].joined(separator: "/") : nil, Int(url.lastPathComponent))
}

/// One change of a stored PR: a row of `pr_events`. `old` and `new` are the column values as text.
public struct PREvent: Equatable, Sendable {
    public enum Field: String, Sendable { case state, ci, approvals, mergeState = "merge_state", isDraft = "is_draft", headSHA = "head_sha" }

    public let repo: String
    public let number: Int
    public let at: Date
    public let field: Field
    public let old: String?
    public let new: String?
}

/// The event notice of one PR: a row of `event_states`.
public struct EventNotice: Equatable, Sendable, Identifiable {
    public let repo: String
    public let number: Int
    public let state: String
    public let payload: EventPayload
    public let tries: Int
    /// When the row was queued or last tried: with `state`, it tells this row from a later queue of the same state.
    public let at: Date
    public var error: String? = nil
    public var sentAt: Date? = nil
    /// A review whose PR the last pass did not want: it waits for a pass that wants it.
    public var held = false

    public var pending: Bool { sentAt == nil && tries < Events.maxTries && !held }
    /// Not sent, and no try is left (EVT-7).
    public var failed: Bool { sentAt == nil && tries >= Events.maxTries }
    /// The PR and its state: a new state of the PR is a new notice, so a dismissed failure of it shows again.
    public var id: String { Self.id(repo: repo, number: number, state: state) }

    static func id(repo: String, number: Int, state: String) -> String { "\(pr(repo: repo, number: number)) \(state)" }

    /// The PR alone: the record has one notice a PR.
    static func pr(repo: String, number: Int) -> String { "\(repo)#\(number)" }
}

public struct ActionStoreError: Error, LocalizedError {
    public let message: String
    /// The SQLite primary result code; nil for an error that SQLite did not report.
    let code: Int32?
    public var errorDescription: String? { message }

    init(message: String, code: Int32? = nil) {
        self.message = message
        self.code = code
    }

    init(_ db: OpaquePointer) {
        self.init(message: String(cString: sqlite3_errmsg(db)), code: sqlite3_extended_errcode(db) & 0xff)
    }
}

/// The app's data store (ADR 0002): passes, their actions, the user's PRs, their changes and merges. One connection;
/// use it from one task or actor at a time. The app is the only writer; other readers open the file read-only.
public final class ActionStore {
    /// Migration n sets `user_version` n. Version 1 is the `actions` table of the first release; a file at
    /// version 0 that has it counts as version 1, so migration 1 makes the table only when it is missing.
    static let migrations = [
        """
        CREATE TABLE IF NOT EXISTS actions(
            id INTEGER PRIMARY KEY, at TEXT NOT NULL, pass_started TEXT NOT NULL, kind TEXT NOT NULL,
            repo TEXT, number INTEGER, url TEXT, ok INTEGER NOT NULL, detail TEXT NOT NULL,
            dry_run INTEGER NOT NULL, source TEXT NOT NULL)
        """,
        // Version 2: one passes row a distinct (pass start, dry run, source); ISO text times become Unix seconds.
        """
        CREATE TABLE passes(
            id INTEGER PRIMARY KEY, started_at INTEGER NOT NULL, finished_at INTEGER, source TEXT NOT NULL,
            trigger TEXT, dry_run INTEGER NOT NULL, error TEXT);
        CREATE INDEX passes_live ON passes(dry_run, started_at);
        INSERT INTO passes(started_at, finished_at, source, dry_run)
            SELECT unixepoch(pass_started), max(unixepoch(at)), source, dry_run FROM actions
            GROUP BY unixepoch(pass_started), dry_run, source ORDER BY min(id);
        ALTER TABLE actions RENAME TO actions_v1;
        CREATE TABLE actions(
            id INTEGER PRIMARY KEY, pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
            at INTEGER NOT NULL, kind TEXT NOT NULL, repo TEXT, number INTEGER, head_sha TEXT,
            ok INTEGER NOT NULL, detail TEXT NOT NULL, data TEXT);
        INSERT INTO actions(id, pass_id, at, kind, repo, number, ok, detail)
            SELECT a.id, p.id, unixepoch(a.at), a.kind, a.repo, a.number, a.ok, a.detail FROM actions_v1 a
            JOIN passes p ON p.started_at = unixepoch(a.pass_started) AND p.dry_run = a.dry_run AND p.source = a.source;
        DROP TABLE actions_v1;
        CREATE INDEX actions_pass ON actions(pass_id);
        CREATE INDEX actions_pr ON actions(repo, number, at);
        CREATE TABLE pull_requests(
            repo TEXT NOT NULL, number INTEGER NOT NULL,
            url TEXT NOT NULL, title TEXT NOT NULL, base TEXT NOT NULL, head_sha TEXT NOT NULL,
            state TEXT NOT NULL, is_draft INTEGER NOT NULL, ci TEXT, approvals INTEGER NOT NULL, review_decision TEXT,
            merge_state TEXT NOT NULL, unresolved_threads INTEGER NOT NULL,
            labels TEXT NOT NULL, linear_keys TEXT NOT NULL, default_merge_method TEXT NOT NULL,
            updated_at INTEGER NOT NULL, first_seen INTEGER NOT NULL, last_seen INTEGER NOT NULL, left_at INTEGER,
            PRIMARY KEY(repo, number));
        CREATE TABLE pr_events(
            id INTEGER PRIMARY KEY, repo TEXT NOT NULL, number INTEGER NOT NULL, at INTEGER NOT NULL,
            field TEXT NOT NULL, old TEXT, new TEXT, handled_at INTEGER);
        CREATE INDEX pr_events_pr ON pr_events(repo, number, at);
        """,
        // Version 3: the user's merged PRs from GitHub search, and the time span that they cover (MGD-2).
        """
        CREATE TABLE merged_prs(
            repo TEXT NOT NULL, number INTEGER NOT NULL, title TEXT NOT NULL, url TEXT NOT NULL,
            created_at INTEGER NOT NULL, merged_at INTEGER NOT NULL, PRIMARY KEY(repo, number));
        CREATE INDEX merged_prs_at ON merged_prs(merged_at);
        CREATE TABLE merged_sync(
            id INTEGER PRIMARY KEY CHECK(id = 1), since INTEGER NOT NULL, until INTEGER NOT NULL, fetched_at INTEGER NOT NULL);
        """,
        // Version 4: no table change. The action kind `close` and the trigger `manual` (PRS-8) are new, so a build
        // that cannot read them stops at the version check (JOB-7) and does not fail on the rows.
        "SELECT 1",
        // Version 5: one row a PR, the last event notice that it was told or is to be told (the event command).
        """
        CREATE TABLE event_states(
            repo TEXT NOT NULL, number INTEGER NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL, payload TEXT NOT NULL,
            tries INTEGER NOT NULL, error TEXT, sent_at INTEGER, at INTEGER NOT NULL, PRIMARY KEY(repo, number));
        """,
    ]

    private let db: OpaquePointer
    /// Where the open moved a damaged file before it made a new one; nil when it moved none.
    public let movedAside: URL?

    /// Opens the file, makes the folder and the file when they do not exist, and runs the migrations above the
    /// file's version. A damaged file (`SQLITE_CORRUPT`, `SQLITE_NOTADB`) is moved aside with its `-wal` and `-shm`
    /// files as `<path>.corrupt-<unix ts>`, and a new file opens once.
    public init(path: URL, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            db = try Self.connect(path)
            movedAside = nil
        } catch let e as ActionStoreError where e.code == SQLITE_CORRUPT || e.code == SQLITE_NOTADB {
            let aside = path.path + ".corrupt-\(Int64(now.timeIntervalSince1970))"
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path.path + suffix) {
                try FileManager.default.moveItem(atPath: path.path + suffix, toPath: aside + suffix)
            }
            db = try Self.connect(path)
            movedAside = URL(filePath: aside)
        }
    }

    /// A second connection, to a file that another one made and has open: a damaged file is an error and stays.
    public init(existing path: URL) throws {
        db = try Self.connect(path)
        movedAside = nil
    }

    deinit { sqlite3_close(db) }

    private static func connect(_ path: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw ActionStoreError(message: message, code: rc & 0xff)
        }
        do {
            sqlite3_busy_timeout(db, 5000)
            // The version comes first, so a file from a newer app stays as it is.
            let version = try Statement(db, "PRAGMA user_version").first { Int($0.int64(0) ?? 0) } ?? 0
            guard version <= migrations.count else {
                throw ActionStoreError(message: "The record has schema version \(version), and this Rounds reads up to "
                                       + "version \(migrations.count). Use a newer Rounds.")
            }
            // Takes effect only before the first table; migrate() vacuums an older file to apply it.
            try exec(db, "PRAGMA auto_vacuum=INCREMENTAL")
            try exec(db, "PRAGMA journal_mode=WAL")
            try exec(db, "PRAGMA synchronous=NORMAL")
            try exec(db, "PRAGMA foreign_keys=ON")
            try migrate(db, from: version)
            return db
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    private static func migrate(_ db: OpaquePointer, from version: Int) throws {
        for (i, sql) in migrations.enumerated() where i >= version {
            try transaction(db) {
                try exec(db, sql)
                try exec(db, "PRAGMA user_version=\(i + 1)")
            }
        }
        // One VACUUM, outside the migration transactions, gives a file from version 1 incremental auto-vacuum.
        if try Statement(db, "PRAGMA auto_vacuum").first({ $0.int64(0) }) != 2 { try exec(db, "VACUUM") }
    }

    // MARK: Passes and actions

    public func beginPass(source: PassSource, trigger: PassTrigger?, dryRun: Bool, at: Date) throws -> Int64 {
        try run("INSERT INTO passes(started_at, source, trigger, dry_run) VALUES(?,?,?,?)",
                [at, source.rawValue, trigger?.rawValue, dryRun])
        return sqlite3_last_insert_rowid(db)
    }

    /// `error`: the pass failed before any action (config, gh, query).
    public func finishPass(_ id: Int64, at: Date, error: String?) throws {
        try run("UPDATE passes SET finished_at = ?, error = ? WHERE id = ?", [at, error, id])
    }

    /// A review is stored as a skip whose data names the reviewer. A Rounds from before the reviewer stops at a kind that
    /// it does not know, so a new kind would need a new schema version, and that Rounds would not open the record (D64).
    /// Of the skips, only a review has a head commit, so the JSON of the many plain skips is not read.
    private static let actionKind =
        "CASE WHEN a.kind = 'skip' AND a.head_sha IS NOT NULL AND json_extract(a.data, '$.reviewer') IS NOT NULL THEN 'review' ELSE a.kind END"

    public func insert(_ r: ActionRecord) throws {
        try run("INSERT INTO actions(pass_id, at, kind, repo, number, head_sha, ok, detail, data) VALUES(?,?,?,?,?,?,?,?,?)",
                [r.passID, r.at, (r.kind == .review ? .skip : r.kind).rawValue, r.repo, r.number, r.headSHA, r.ok, r.detail, r.data])
    }

    /// The latest live (not dry) pass with at least one action or an error; nil when there is none.
    public func lastLivePass() throws -> PassSummary? {
        try summaries(where: "dry_run = 0 AND \(Self.notManual) AND (error IS NOT NULL OR EXISTS(SELECT 1 FROM actions WHERE pass_id = passes.id))",
                      limit: 1).first
    }

    /// The start of the latest live pass, with or without actions: the scheduler counts the next pass from it.
    public func lastLivePassStart() throws -> Date? {
        try Statement(db, "SELECT max(started_at) FROM passes WHERE dry_run = 0 AND \(Self.notManual)").first { $0.date(0) } ?? nil
    }

    /// A manual merge or close is in Activity, but it is not the last pass of the menu and does not move the schedule.
    static let notManual = "(\"trigger\" IS NULL OR \"trigger\" != 'manual')"

    /// The actions of one pass, oldest first.
    public func actions(passID: Int64) throws -> [ActionRecord] {
        try rows("a.pass_id = ? ORDER BY a.id", [passID]).map(\.record)
    }

    private struct StoredAction {
        let id: Int64
        let record: ActionRecord
        let passStarted: Date
        let trigger: String
    }

    private func rows(_ condition: String, _ values: [(any SQLValue)?]) throws -> [StoredAction] {
        let s = try Statement(db, """
            SELECT a.at, \(Self.actionKind), a.repo, a.number, a.head_sha, a.ok, a.detail, a.data, a.pass_id, a.id,
                p.started_at, p.trigger, p.source
            FROM actions a JOIN passes p ON p.id = a.pass_id WHERE \(condition)
            """, values)
        var out: [StoredAction] = []
        while try s.step() {
            let record = ActionRecord(passID: s.int64(8) ?? 0, at: s.date(0) ?? .distantPast, kind: try Self.kind(s.text(1)), repo: s.text(2),
                                      number: s.int64(3).map(Int.init), headSHA: s.text(4), ok: s.int64(5) != 0,
                                      detail: s.text(6) ?? "", data: s.text(7))
            out.append(StoredAction(id: s.int64(9) ?? 0, record: record, passStarted: s.date(10) ?? .distantPast,
                                    trigger: PRList.triggerName(s.text(11).flatMap(PassTrigger.init(rawValue:)), try Self.source(s.text(12)))))
        }
        return out
    }

    /// The latest passes, newest first.
    func summaries(where condition: String, limit: Int) throws -> [PassSummary] {
        let s = try Statement(db, """
            SELECT p.id, p.started_at, p.finished_at, p.source, p.trigger, p.dry_run, p.error, \(Self.actionKind) AS action_kind, a.ok, count(a.id)
            FROM (SELECT * FROM passes WHERE \(condition) ORDER BY started_at DESC, id DESC LIMIT ?) p
            LEFT JOIN actions a ON a.pass_id = p.id
            GROUP BY p.id, action_kind, a.ok
            ORDER BY p.started_at DESC, p.id DESC
            """, [limit])
        var out: [PassSummary] = []
        while try s.step() {
            let id = s.int64(0) ?? 0
            if out.last?.id != id {
                let error = s.text(6)
                out.append(PassSummary(id: id, started: s.date(1) ?? .distantPast, finished: s.date(2), source: try Self.source(s.text(3)),
                                       trigger: s.text(4).flatMap(PassTrigger.init(rawValue:)), dryRun: s.int64(5) != 0,
                                       error: error, counts: error == nil ? [:] : [.error: 1]))
            }
            if let kind = s.text(7) {
                let key = PassSummary.countKind(try Self.kind(kind), ok: s.int64(8) != 0, dryRun: out[out.count - 1].dryRun)
                out[out.count - 1].counts[key, default: 0] += Int(s.int64(9) ?? 0)
            }
        }
        return out
    }

    private static func source(_ text: String?) throws -> PassSource {
        guard let source = text.flatMap(PassSource.init(rawValue:)) else {
            throw ActionStoreError(message: "unknown pass source \(text ?? "null")")
        }
        return source
    }

    private static func kind(_ text: String?) throws -> ActionRecord.Kind {
        guard let kind = text.flatMap(ActionRecord.Kind.init(rawValue:)) else {
            throw ActionStoreError(message: "unknown action kind \(text ?? "null")")
        }
        return kind
    }

    // MARK: Activity

    /// A pass of the rules that worked (`PassSummary.isGood`).
    private static let goodPass = "(dry_run = 0 AND finished_at IS NOT NULL AND error IS NULL AND \(notManual))"
    /// A skip that did nothing and asked nobody, with no read of its JSON (`actionKind`).
    private static let plainSkip = "(a.kind = 'skip' AND a.ok = 1 AND a.head_sha IS NULL)"
    /// A row of Auto Merge or of My PRs; the others are of Auto Review. The log line tells a skip, also from before `data`.
    private static let isOwn = "(a.kind IN ('merge', 'close') OR (a.kind = 'skip' AND instr(a.detail, ' (merge): ') > 0))"
    private static let interrupted =
        "ifnull(json_extract(a.data, '$.reason') IN (\(Pass.interruptions.map { "'\($0)'" }.joined(separator: ","))), 0)"

    /// What Activity shows from `since` on, in one read transaction. `hiding`: the dry run that the page shows by itself (D55).
    public func activity(since: Date, dryRun: Bool, hiding: Int64? = nil) throws -> ActivitySnapshot {
        try Self.transaction(db, begin: "BEGIN") {
            let good = dryRun ? nil : try summaries(where: Self.goodPass, limit: 1).first
            // From the last good pass when it is older: the pass errors after it are still open.
            let start = min(since, dryRun ? since : good?.started ?? .distantPast)
            let failures = dryRun ? (shown: [], more: false) : try failures()
            return ActivitySnapshot(
                since: since, dryRun: dryRun,
                passes: try summaries(where: "dry_run = \(dryRun ? 1 : 0) AND started_at >= \(Int64(max(0, start.timeIntervalSince1970)))",
                                      limit: -1).filter { $0.id != hiding },
                actions: try rows("p.dry_run = ? AND p.started_at >= ? AND NOT \(Self.plainSkip) ORDER BY a.id DESC", [dryRun, since])
                    .map(\.record).filter { $0.passID != hiding },
                latest: try good.map { try actions(passID: $0.id) } ?? [],
                failures: failures.shown, moreFailures: failures.more,
                reviews: dryRun ? [] : try eventNotices().filter { $0.payload.kind == .review })
        }
    }

    /// The failed actions, by PR and oldest first, each with what ended it before the next failure of the PR. The PR that
    /// failed last comes first, and the read stops after `ActivityFeed.maxOpen` PRs with an open failure (`more`).
    private func failures() throws -> (shown: [ActivitySnapshot.Failure], more: Bool) {
        let all = try rows("a.ok = 0 AND a.repo IS NOT NULL AND p.dry_run = 0 ORDER BY a.id", [])
        var shown: [ActivitySnapshot.Failure] = [], open = 0
        for pr in Dictionary(grouping: all, by: \.record.url).values.sorted(by: { $0[$0.count - 1].id > $1[$1.count - 1].id }) {
            let failures = try pr.enumerated().map { i, f in
                ActivitySnapshot.Failure(record: f.record, ended: try ended(f, before: i + 1 < pr.count ? pr[i + 1] : nil))
            }
            if failures.last?.ended == nil { open += 1 }
            if open > ActivityFeed.maxOpen { return (shown, true) }
            shown += failures
        }
        return (shown, false)
    }

    /// Only a later live try of the same rule on the PR, or the end of the PR, is a proof. A pass that does not have the PR
    /// proves nothing: a teammate's PR also leaves the search 72 hours after it was created (GH-8).
    private func ended(_ f: StoredAction, before next: StoredAction?) throws -> ActivitySnapshot.Ended? {
        let r = f.record, pr: [(any SQLValue)?] = [r.repo, r.number]
        let later = "a.repo = ? AND a.number = ? AND a.at BETWEEN ? AND ? AND a.id > ? AND a.id < ? AND a.ok = 1 AND p.dry_run = 0"
        let range: [(any SQLValue)?] = pr + [r.at, next?.record.at ?? .distantFuture, f.id, next?.id ?? .max]
        if let done = try rows("\(later) AND NOT \(Self.plainSkip) ORDER BY a.at, a.id LIMIT 1", range).first {
            return .action(done.record.kind, done.record.at)
        }
        if next == nil, let left = try Statement(db, "SELECT left_at FROM pull_requests WHERE repo = ? AND number = ? AND state != 'open' AND left_at >= ?",
                                                 pr + [r.at]).first({ $0.date(0) }) ?? nil {
            return .left(left)
        }
        // No pass closes a PR, and Auto Review skips the user's own PR in each pass, also while its merge fails.
        guard r.kind != .close else { return nil }
        return try rows("\(later) AND \(Self.isOwn) = ? AND a.pass_id > ? AND \(Self.goodPass) AND NOT \(Self.interrupted) ORDER BY a.at, a.id LIMIT 1",
                        range + [r.kind == .merge, r.passID]).first.map { .pass($0.passStarted) }
    }

    /// What the live passes did with one PR, newest first: passes in a row with the same result are one entry, at most 20.
    public func history(repo: String, number: Int) throws -> [PRHistoryEntry] {
        let reviews = try eventNotices().filter { $0.payload.kind == .review && $0.repo == repo && $0.number == number }
        let all = try rows("a.repo = ? AND a.number = ? AND p.dry_run = 0 ORDER BY a.at DESC, a.id DESC", [repo, number])
        let asked = ActivityFeed.Asked(all.map(\.record), reviews)
        var out: [PRHistoryEntry] = [], passID: Int64?
        for row in all {
            guard let status = ActivityFeed.historyText(row.record, asked: asked) else { continue }
            if out.last?.status == status {
                out[out.count - 1].at = row.record.at
                out[out.count - 1].trigger = row.trigger
                if passID != row.record.passID { out[out.count - 1].passes += 1 }
            } else {
                if out.count == 20 { break }
                out.append(PRHistoryEntry(at: row.record.at, status: status, trigger: row.trigger, passes: 1))
            }
            passID = row.record.passID
        }
        return out
    }

    /// Each PR's newest skip from `since` on whose title, repo, number, author or reason has `text`, newest first.
    /// shortcut: SQLite ignores the case of ASCII letters only, use a function of the app when a title needs more.
    public func skips(matching text: String, since: Date, dryRun: Bool) throws -> [ActionRecord] {
        let like = "%" + text.replacing(/[%_\\]/) { "\\" + $0.output } + "%"
        return try rows("""
            a.id IN (
                SELECT max(a.id) FROM actions a JOIN passes p ON p.id = a.pass_id
                WHERE p.dry_run = ? AND p.started_at >= ? AND \(Self.plainSkip) AND a.repo IS NOT NULL
                    AND a.repo || ' #' || a.number || ' · ' || ifnull(json_extract(a.data, '$.author'), '') || char(10)
                        || ifnull(json_extract(a.data, '$.title'), '') || char(10)
                        || replace(ifnull(json_extract(a.data, '$.reason'), ''), 'House Rules was ', 'Automation was ')
                        LIKE ? ESCAPE '\\'
                GROUP BY a.repo, a.number)
            ORDER BY a.id DESC
            """, [dryRun, since, like]).map(\.record)
    }

    // MARK: The user's PRs

    /// Stores the open PRs of one fetch. A stored open PR missing from the list becomes `left`. Each change of a
    /// tracked field of a stored PR adds one `pr_events` row; the first sight of a PR adds none. Returns the new events.
    @discardableResult
    public func savePRs(_ prs: [PullRequest], at: Date) throws -> [PREvent] {
        try transaction {
            var stored: [PRKey: (state: String, tracked: [(PREvent.Field, String?)])] = [:]
            let s = try Statement(db, "SELECT repo, number, state, ci, approvals, merge_state, is_draft, head_sha FROM pull_requests")
            while try s.step() {
                stored[PRKey(repo: s.text(0) ?? "", number: Int(s.int64(1) ?? 0))] = (s.text(2) ?? "", [
                    (.ci, s.text(3)), (.approvals, s.text(4)), (.mergeState, s.text(5)), (.isDraft, s.text(6)), (.headSHA, s.text(7)),
                ])
            }
            var events: [PREvent] = []
            let event = { (key: PRKey, field: PREvent.Field, old: String?, new: String?) in
                events.append(PREvent(repo: key.repo, number: key.number, at: at, field: field, old: old, new: new))
            }
            for pr in prs {
                let key = PRKey(repo: pr.repo, number: pr.number)
                if let old = stored.removeValue(forKey: key) {
                    // GitHub cannot reopen a merged PR: a fetch that started before the merge still lists it.
                    if old.state == "merged" { continue }
                    if old.state != "open" { event(key, .state, old.state, "open") }
                    for ((field, before), (_, after)) in zip(old.tracked, Self.tracked(pr)) where before != after {
                        event(key, field, before, after)
                    }
                }
                try run("""
                    INSERT INTO pull_requests(repo, number, url, title, base, head_sha, state, is_draft, ci, approvals,
                        review_decision, merge_state, unresolved_threads, labels, linear_keys, default_merge_method,
                        updated_at, first_seen, last_seen)
                    VALUES(?,?,?,?,?,?,'open',?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(repo, number) DO UPDATE SET url = excluded.url, title = excluded.title, base = excluded.base,
                        head_sha = excluded.head_sha, state = 'open', is_draft = excluded.is_draft, ci = excluded.ci,
                        approvals = excluded.approvals, review_decision = excluded.review_decision,
                        merge_state = excluded.merge_state, unresolved_threads = excluded.unresolved_threads,
                        labels = excluded.labels, linear_keys = excluded.linear_keys,
                        default_merge_method = excluded.default_merge_method, updated_at = excluded.updated_at,
                        last_seen = excluded.last_seen, left_at = NULL
                    """, [pr.repo, pr.number, pr.url.absoluteString, pr.title, pr.base, pr.headOid, pr.isDraft, pr.rollupState,
                          pr.approvals, pr.reviewDecision, pr.mergeStateStatus, pr.unresolvedThreads, try Self.json(pr.labels),
                          try Self.json(pr.linearKeys), pr.defaultMergeMethod, pr.updatedAt, at, at])
            }
            for (key, old) in stored.sorted(by: { ($0.key.repo, $0.key.number) < ($1.key.repo, $1.key.number) })
            where old.state == "open" {
                try run("UPDATE pull_requests SET state = 'left', left_at = ? WHERE repo = ? AND number = ?", [at, key.repo, key.number])
                event(key, .state, "open", "left")
            }
            for e in events {
                try run("INSERT INTO pr_events(repo, number, at, field, old, new) VALUES(?,?,?,?,?,?)",
                        [e.repo, e.number, e.at, e.field.rawValue, e.old, e.new])
            }
            return events
        }
    }

    /// After the app merged a PR: its state becomes `merged`, so the next save does not mark it `left`.
    public func markMerged(repo: String, number: Int, at: Date) throws {
        try transaction {
            let old = try Statement(db, "SELECT state FROM pull_requests WHERE repo = ? AND number = ?", [repo, number])
                .first { $0.text(0) } ?? nil
            guard let old, old != "merged" else { return }
            try run("UPDATE pull_requests SET state = 'merged', left_at = ? WHERE repo = ? AND number = ?", [at, repo, number])
            try run("INSERT INTO pr_events(repo, number, at, field, old, new) VALUES(?,?,?,'state',?,'merged')",
                    [repo, number, at, old])
        }
    }

    /// The stored open PRs, newest update first.
    public func openPRs() throws -> [PullRequest] {
        let s = try Statement(db, """
            SELECT repo, number, title, url, base, is_draft, updated_at, review_decision, approvals, ci, linear_keys,
                head_sha, merge_state, unresolved_threads, labels, default_merge_method
            FROM pull_requests WHERE state = 'open' ORDER BY updated_at DESC, repo, number
            """)
        var out: [PullRequest] = []
        while try s.step() {
            guard let url = s.text(3).flatMap(URL.init(string:)) else {
                throw ActionStoreError(message: "bad PR URL \(s.text(3) ?? "null")")
            }
            out.append(PullRequest(
                repo: s.text(0) ?? "", number: Int(s.int64(1) ?? 0), title: s.text(2) ?? "", url: url, base: s.text(4) ?? "",
                isDraft: s.int64(5) != 0, updatedAt: s.date(6) ?? .distantPast, reviewDecision: s.text(7),
                approvals: Int(s.int64(8) ?? 0), rollupState: s.text(9), linearKeys: try Self.strings(s.text(10)),
                headOid: s.text(11) ?? "", mergeStateStatus: s.text(12) ?? "", unresolvedThreads: Int(s.int64(13) ?? 0),
                labels: try Self.strings(s.text(14)), defaultMergeMethod: s.text(15) ?? ""))
        }
        return out
    }

    /// The time of the last `savePRs`; nil when no PR was ever saved.
    public func lastPRSave() throws -> Date? {
        try Statement(db, "SELECT max(last_seen) FROM pull_requests").first { $0.date(0) } ?? nil
    }

    // MARK: Merged PRs

    /// Stores the merges of one fetch and the span that it asked. The stored span grows to include it: a fetch asks only
    /// spans next to the stored one (MGD-3), so the span stays whole. Saving a PR again updates it.
    public func saveMerged(_ prs: [MergedPR], covering span: DateInterval, at: Date) throws {
        try transaction {
            for pr in prs {
                try run("""
                    INSERT INTO merged_prs(repo, number, title, url, created_at, merged_at) VALUES(?,?,?,?,?,?)
                    ON CONFLICT(repo, number) DO UPDATE SET title = excluded.title, url = excluded.url,
                        created_at = excluded.created_at, merged_at = excluded.merged_at
                    """, [pr.repo, pr.number, pr.title, pr.url.absoluteString, pr.createdAt, pr.mergedAt])
            }
            try run("""
                INSERT INTO merged_sync(id, since, until, fetched_at) VALUES(1,?,?,?)
                ON CONFLICT(id) DO UPDATE SET since = min(since, excluded.since), until = max(until, excluded.until),
                    fetched_at = excluded.fetched_at
                """, [span.start, span.end, at])
        }
    }

    /// The stored merges from `from` to `to`, oldest first.
    public func mergedPRs(from: Date, to: Date) throws -> [MergedPR] {
        let s = try Statement(db, """
            SELECT repo, number, title, url, created_at, merged_at FROM merged_prs
            WHERE merged_at >= ? AND merged_at <= ? ORDER BY merged_at, repo, number
            """, [from, to])
        var out: [MergedPR] = []
        while try s.step() {
            guard let url = s.text(3).flatMap(URL.init(string:)) else {
                throw ActionStoreError(message: "bad PR URL \(s.text(3) ?? "null")")
            }
            out.append(MergedPR(repo: s.text(0) ?? "", number: Int(s.int64(1) ?? 0), title: s.text(2) ?? "", url: url,
                                createdAt: s.date(4) ?? .distantPast, mergedAt: s.date(5) ?? .distantPast))
        }
        return out
    }

    /// The span that the stored merges cover; nil before the first fetch.
    public func mergedSpan() throws -> MergedSpan? {
        try Statement(db, "SELECT since, until, fetched_at FROM merged_sync WHERE id = 1").first { s in
            MergedSpan(since: s.date(0) ?? .distantPast, until: s.date(1) ?? .distantPast, fetchedAt: s.date(2) ?? .distantPast)
        }
    }

    private struct PRKey: Hashable {
        let repo: String
        let number: Int
    }

    /// The fields whose change adds an event (state aside), as the column text that SQLite returns for them.
    private static func tracked(_ pr: PullRequest) -> [(PREvent.Field, String?)] {
        [(.ci, pr.rollupState), (.approvals, String(pr.approvals)), (.mergeState, pr.mergeStateStatus),
         (.isDraft, pr.isDraft ? "1" : "0"), (.headSHA, pr.headOid)]
    }

    private static func json(_ list: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
    }

    private static func strings(_ text: String?) throws -> [String] {
        try JSONDecoder().decode([String].self, from: Data((text ?? "[]").utf8))
    }

    // MARK: Event notices

    /// Queues the notice of one PR, or clears its blocked notice. Returns true when it queued a new state. The same state again changes
    /// nothing. A merged row is final.
    @discardableResult
    public func apply(_ change: EventChange, at: Date) throws -> Bool {
        switch change {
        case .queue(let p, let state):
            try run("""
                INSERT INTO event_states(repo, number, kind, state, payload, tries, at) VALUES(?,?,?,?,?,0,?)
                ON CONFLICT(repo, number) DO UPDATE SET kind = excluded.kind, state = excluded.state,
                    payload = excluded.payload, tries = 0, error = NULL, sent_at = NULL, at = excluded.at
                WHERE event_states.kind != 'merged' AND event_states.state != excluded.state
                """, [p.repo, p.number, p.kind.rawValue, state, try Self.stored(p), at])
            return sqlite3_changes(db) > 0
        case .clear(let repo, let number):
            try run("DELETE FROM event_states WHERE repo = ? AND number = ? AND kind = 'blocked'", [repo, number])
            return false
        }
    }

    /// After a fetch: deletes the blocked notice of each PR that is no longer open (closed, or merged elsewhere), so no
    /// command runs for it.
    public func clearBlockedEvents(open prs: [PullRequest]) throws {
        let open = Set(prs.map { PRKey(repo: $0.repo, number: $0.number) })
        let s = try Statement(db, "SELECT repo, number FROM event_states WHERE kind = 'blocked'")
        var gone: [PRKey] = []
        while try s.step() {
            let key = PRKey(repo: s.text(0) ?? "", number: Int(s.int64(1) ?? 0))
            if !open.contains(key) { gone.append(key) }
        }
        try transaction {
            for k in gone { try run("DELETE FROM event_states WHERE repo = ? AND number = ? AND kind = 'blocked'", [k.repo, k.number]) }
        }
    }

    /// `EventNotice.id` in SQL.
    private static let noticeID = "repo || '#' || number || ' ' || state"

    /// The column `kind` of a review that the last pass did not want. It keeps its tries and is not sent.
    private static let heldReview = "review_held"
    private static let isReview = "kind IN ('review', '\(heldReview)')"

    /// The stored review notices by PR (`EventNotice.pr`), sent or not.
    func askedReviews() throws -> [String: EventNotice] {
        Dictionary(uniqueKeysWithValues: try eventNotices().filter { $0.payload.kind == .review }.map { (EventNotice.pr(repo: $0.repo, number: $0.number), $0) })
    }

    /// The plan of a pass that asks the reviewer one time for each head commit and base, and for each request.
    public func plan(_ snap: GitHubData.Snapshot, config c: ConfigFields, includeOff: Bool = false) throws -> [Pass.Action] {
        Pass.plan(snap, config: c, includeOff: includeOff, asked: c.approve.reviewer.isEmpty ? [:] : try askedReviews())
    }

    /// After a pass, for the reviews that are not sent. One that is not in `wanted` (ids) goes, so a PR that closed, went
    /// red or got a review sends nothing late. After a try, or during one (`sending`), it is held instead, so it gets no
    /// new tries when a later pass wants it again.
    func keepReviews(_ wanted: Set<String>, sending: String?) throws {
        let ids = try Self.json(Array(wanted)), listed = "\(Self.noticeID) IN (SELECT value FROM json_each(?))"
        try transaction {
            try run("DELETE FROM event_states WHERE \(Self.isReview) AND sent_at IS NULL AND tries = 0 AND \(Self.noticeID) IS NOT ? AND NOT \(listed)",
                    [sending, ids])
            try run("UPDATE event_states SET kind = CASE WHEN \(listed) THEN 'review' ELSE '\(Self.heldReview)' END WHERE \(Self.isReview) AND sent_at IS NULL",
                    [ids])
        }
    }

    /// The payload as the record keeps it. The column `kind` tells a review; its JSON has the kind `test` and a merge
    /// method, because a Rounds from before the reviewer decodes each row, and it never sends a stored `test` (D64).
    private static func stored(_ p: EventPayload) throws -> String {
        var p = p
        if p.kind == .review { (p.kind, p.mergeMethod) = (.test, "") }
        return String(decoding: try p.json(), as: UTF8.self)
    }

    /// The notices to send, oldest first.
    public func pendingEvents() throws -> [EventNotice] {
        try eventNotices().filter(\.pending)
    }

    /// Every stored notice, oldest first.
    public func eventNotices() throws -> [EventNotice] {
        let s = try Statement(db, "SELECT repo, number, state, payload, tries, at, error, sent_at, kind FROM event_states ORDER BY at, rowid")
        var out: [EventNotice] = []
        while try s.step() {
            var payload = try JSONDecoder().decode(EventPayload.self, from: Data((s.text(3) ?? "").utf8))
            let held = s.text(8) == Self.heldReview
            if held || s.text(8) == EventKind.review.rawValue { (payload.kind, payload.mergeMethod) = (.review, nil) }
            out.append(EventNotice(repo: s.text(0) ?? "", number: Int(s.int64(1) ?? 0), state: s.text(2) ?? "",
                                   payload: payload,
                                   tries: Int(s.int64(4) ?? 0), at: s.date(5) ?? .distantPast, error: s.text(6), sentAt: s.date(7),
                                   held: held))
        }
        return out
    }

    /// Send Again, or a new bot: the notices get their tries back, so the next sweep sends them. A sent notice stays sent.
    public func resetTries(_ notices: [EventNotice]) throws {
        try transaction {
            for e in notices {
                try run("UPDATE event_states SET tries = 0, error = NULL WHERE repo = ? AND number = ? AND state = ? AND sent_at IS NULL",
                        [e.repo, e.number, e.state])
            }
        }
    }

    /// Only the same row: a newer row that replaced it, also one of the same state, stays pending.
    /// `payload` is the one that the try sent, with the recipient at that time; nil keeps the stored one. A review also
    /// stamps the action that queued it, because the notice goes when the PR gets its next one.
    public func eventSent(_ e: EventNotice, payload: EventPayload? = nil, at: Date) throws {
        try transaction {
            try run("UPDATE event_states SET sent_at = ?, payload = COALESCE(?, payload) WHERE repo = ? AND number = ? AND state = ? AND at = ?",
                    [at, try payload.map(Self.stored), e.repo, e.number, e.state, e.at])
            guard e.payload.kind == .review, sqlite3_changes(db) > 0 else { return }
            try run("""
                UPDATE actions SET data = json_set(data, '$.sentAt', ?) WHERE id = (
                    SELECT a.id FROM actions a JOIN passes p ON p.id = a.pass_id
                    WHERE a.repo = ? AND a.number = ? AND a.head_sha = ? AND a.ok = 1 AND p.dry_run = 0 AND \(Self.actionKind) = 'review'
                        AND json_extract(a.data, '$.sentAt') IS NULL ORDER BY a.id DESC LIMIT 1)
                """, [at, e.repo, e.number, e.payload.headSHA])
        }
    }

    /// Counts a failed send and moves the notice after the others. Returns its tries; 0 when a newer state replaced it.
    public func eventFailed(_ e: EventNotice, payload: EventPayload? = nil, error: String, at: Date) throws -> Int {
        try Statement(db, """
            UPDATE event_states SET tries = tries + 1, error = ?, at = ?, payload = COALESCE(?, payload)
            WHERE repo = ? AND number = ? AND state = ? AND at = ? RETURNING tries
            """, [error, at, try payload.map(Self.stored), e.repo, e.number, e.state, e.at])
            .first { Int($0.int64(0) ?? 0) } ?? 0
    }

    // MARK: Retention

    /// At app launch: deletes dry-run passes older than 7 days, skips older than 30 days, merged PRs older than
    /// 400 days (the stored span then starts at that day) and event notices older than 90 days that were sent or have no
    /// more tries, or that no pass wants. A notice that waits (for Orca, EVT-7) has no age limit. Approvals, merges, errors and PR changes stay.
    public func prune(now: Date) throws {
        try transaction {
            try run("DELETE FROM passes WHERE dry_run = 1 AND started_at < ?", [now.addingTimeInterval(-7 * 86_400)])
            try run("DELETE FROM actions AS a WHERE \(Self.actionKind) = 'skip' AND at < ?", [now.addingTimeInterval(-30 * 86_400)])
            let mergedCutoff = now.addingTimeInterval(-400 * 86_400)
            try run("DELETE FROM merged_prs WHERE merged_at < ?", [mergedCutoff])
            try run("UPDATE merged_sync SET since = max(since, ?)", [mergedCutoff])
            try run("DELETE FROM event_states WHERE at < ? AND (sent_at IS NOT NULL OR tries >= ? OR kind = '\(Self.heldReview)')",
                    [now.addingTimeInterval(-90 * 86_400), Events.maxTries])
        }
        try Self.exec(db, "PRAGMA incremental_vacuum")
    }

    // MARK: SQLite

    private func run(_ sql: String, _ values: [(any SQLValue)?] = []) throws {
        let s = try Statement(db, sql, values)
        while try s.step() {}
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try Self.transaction(db, body)
    }

    private static func transaction<T>(_ db: OpaquePointer, begin: String = "BEGIN IMMEDIATE", _ body: () throws -> T) throws -> T {
        try exec(db, begin)
        do {
            let result = try body()
            try exec(db, "COMMIT")
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ActionStoreError(db) }
    }
}

/// A value that binds to a statement parameter. A Date binds as Unix seconds (UTC).
private protocol SQLValue {
    func bind(_ s: OpaquePointer, _ i: Int32)
}

extension Int64: SQLValue { fileprivate func bind(_ s: OpaquePointer, _ i: Int32) { sqlite3_bind_int64(s, i, self) } }
extension Int: SQLValue { fileprivate func bind(_ s: OpaquePointer, _ i: Int32) { sqlite3_bind_int64(s, i, Int64(self)) } }
extension Bool: SQLValue { fileprivate func bind(_ s: OpaquePointer, _ i: Int32) { sqlite3_bind_int(s, i, self ? 1 : 0) } }
extension Date: SQLValue {
    fileprivate func bind(_ s: OpaquePointer, _ i: Int32) { sqlite3_bind_int64(s, i, Int64(timeIntervalSince1970.rounded(.down))) }
}
extension String: SQLValue {
    fileprivate func bind(_ s: OpaquePointer, _ i: Int32) {
        sqlite3_bind_text(s, i, self, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}

/// One prepared statement with its values bound; finalized when released.
private final class Statement {
    private let db: OpaquePointer
    private let s: OpaquePointer

    init(_ db: OpaquePointer, _ sql: String, _ values: [(any SQLValue)?] = []) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw ActionStoreError(db) }
        self.db = db
        s = handle
        for (i, value) in values.enumerated() {
            if let value { value.bind(s, Int32(i + 1)) } else { sqlite3_bind_null(s, Int32(i + 1)) }
        }
    }

    deinit { sqlite3_finalize(s) }

    /// True when a row is ready, false when the statement is done.
    func step() throws -> Bool {
        switch sqlite3_step(s) {
        case SQLITE_ROW: true
        case SQLITE_DONE: false
        default: throw ActionStoreError(db)
        }
    }

    /// The first row, read by `read`; nil when there is no row.
    func first<T>(_ read: (Statement) -> T) throws -> T? {
        try step() ? read(self) : nil
    }

    func int64(_ i: Int32) -> Int64? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_int64(s, i) }
    func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
    func date(_ i: Int32) -> Date? { int64(i).map { Date(timeIntervalSince1970: TimeInterval($0)) } }
}
