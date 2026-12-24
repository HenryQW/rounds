import Foundation
import SQLite3

/// One Codex thread the user started (spec 2.6), from the `threads` table of `~/.codex/state_5.sqlite`.
public struct CodexThread: Sendable, Equatable {
    public let id: String
    public let title: String
    /// The thread has no name, so Codex and `title` give the text of its first message.
    public let titleIsPrompt: Bool
    public let cwd: String
    public let branch: String?
    public let updatedAt: Date
    public let rolloutPath: String
    /// The thread that started this subagent thread; nil for a thread the user started.
    public let parentId: String?

    public init(id: String, title: String, cwd: String, branch: String?, updatedAt: Date, rolloutPath: String, parentId: String? = nil,
                titleIsPrompt: Bool = false) {
        (self.id, self.title, self.cwd, self.branch, self.updatedAt, self.rolloutPath) = (id, title, cwd, branch, updatedAt, rolloutPath)
        (self.parentId, self.titleIsPrompt) = (parentId, titleIsPrompt)
    }
}

extension CodexThread {
    /// No activity for `limit` seconds, in the database or the hooks.
    public func isAged(hook: HookState?, now: Date, after limit: TimeInterval) -> Bool {
        now.timeIntervalSince(max(updatedAt, hook?.newest.at ?? .distantPast)) > limit
    }
}

public enum CodexError: Error, Equatable {
    case database(String)
}

/// Threads that are not archived: the ones the user started (a plain `source`), and subagent threads, whose JSON
/// `source` names the parent thread and the agent's nickname. Reviews (`{"subagent":{"other":"guardian"}}`) stay out.
private let threadsQuery = """
    SELECT id, rollout_path, cwd, COALESCE(NULLIF(nickname, ''), NULLIF(name, ''), NULLIF(title, ''), preview), git_branch,
           COALESCE(updated_at_ms, updated_at * 1000), parent, COALESCE(NULLIF(nickname, ''), NULLIF(name, '')) IS NULL
    FROM (SELECT *, CASE WHEN json_valid(source) THEN json_extract(source, '$.subagent.thread_spawn.parent_thread_id') END AS parent,
                    CASE WHEN json_valid(source) THEN json_extract(source, '$.subagent.thread_spawn.agent_nickname') END AS nickname
          FROM threads)
    WHERE archived = 0 AND (parent IS NOT NULL OR (COALESCE(thread_source, 'user') = 'user' AND source NOT LIKE '{%'))
    """

/// Reads the threads read-only; Codex keeps writing the database while this runs.
public func loadCodexThreads(database: URL) throws(CodexError) -> [CodexThread] {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    func failure() -> CodexError { .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open") }
    guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw failure() }
    sqlite3_busy_timeout(db, 500)
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, threadsQuery, -1, &statement, nil) == SQLITE_OK else { throw failure() }
    func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
    var threads: [CodexThread] = []
    while true {
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return threads
        case SQLITE_ROW:
            guard let id = text(0) else { continue }
            threads.append(CodexThread(id: id, title: text(3) ?? "", cwd: text(2) ?? "", branch: text(4).flatMap { $0.isEmpty ? nil : $0 },
                                       updatedAt: Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 5)) / 1000),
                                       rolloutPath: text(1) ?? "", parentId: text(6), titleIsPrompt: sqlite3_column_int(statement, 7) != 0))
        default: throw failure()
        }
    }
}

/// The last turn edge in a thread's rollout file.
public struct CodexTurn: Sendable, Equatable {
    public enum Kind: String, Sendable { case started, completed, aborted }
    public let kind: Kind
    public let at: Date

    public init(kind: Kind, at: Date) {
        self.kind = kind
        self.at = at
    }
}

private let turnEvents: [String: CodexTurn.Kind] = ["task_started": .started, "task_complete": .completed, "turn_aborted": .aborted]

/// The newest `task_started`, `task_complete` or `turn_aborted` event in the tail of a rollout file (JSON lines).
public func parseCodexRollout(_ tail: Data) -> CodexTurn? {
    for line in tail.split(separator: UInt8(ascii: "\n")).reversed() {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], o["type"] as? String == "event_msg",
              let type = (o["payload"] as? [String: Any])?["type"] as? String, let kind = turnEvents[type],
              let stamp = o["timestamp"] as? String,
              let at = (try? Date(stamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
                ?? (try? Date(stamp, strategy: .iso8601)) else { continue }
        return CodexTurn(kind: kind, at: at)
    }
    return nil
}

/// The tail of a rollout file for `parseCodexRollout`: 64 KB, or `largeTailBytes` when the last turn edge is further back.
public func readCodexRolloutTail(_ url: URL) -> Data {
    let tail = readTail(url)
    return parseCodexRollout(tail) == nil ? readTail(url, maxBytes: largeTailBytes) : tail
}

/// The text of the first user message in the head of a rollout file, without the context blocks Codex adds
/// (`<environment_context>`, also after whitespace, and the `# AGENTS.md instructions` block).
public func firstUserPrompt(codexRollout data: Data) -> String? {
    for line in data.split(separator: UInt8(ascii: "\n")) {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], o["type"] as? String == "response_item",
              let p = o["payload"] as? [String: Any], p["type"] as? String == "message", p["role"] as? String == "user" else { continue }
        let text = (p["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "input_text" }
            .compactMap { $0["text"] as? String }.filter { !$0.drop(while: \.isWhitespace).hasPrefix("<") && !$0.hasPrefix("# AGENTS.md instructions") }
            .joined(separator: "\n")
        if !text.isEmpty { return text }
    }
    return nil
}

/// A Codex thread's state: the newer of the last hook event and the last rollout turn edge. Hooks carry the
/// waiting state and tool names; the rollout covers threads that ran without hooks. `live`: a Codex process runs.
/// `aged`: quiet for the Aged time, so neither Working nor Needs input, as in `classifyPi`: Codex ended in that state.
public func classifyCodex(_ thread: CodexThread, hook: HookState?, turn: CodexTurn?, live: Bool, aged: Bool = false) -> SessionStatus {
    decideCodex(thread, hook: hook, turn: turn, live: live, aged: aged).status
}

/// `classifyCodex` with the rule that decided the state (spec 3.4).
func decideCodex(_ thread: CodexThread, hook: HookState?, turn: CodexTurn?, live: Bool, aged: Bool) -> (status: SessionStatus, rule: StateRule) {
    func quiet(_ state: SessionState, _ rule: String) -> (status: SessionStatus, rule: StateRule) {
        (SessionStatus(state, since: thread.updatedAt), StateRule(nil, rule))
    }
    let active = live && !aged, offline = quiet(.offline, live ? "Quiet for the Aged time" : "Codex is not running")
    // Codex goes on after a "no", with no event of the refused tool; a call that runs beside the question starts with it.
    let hook = hook.map { h in
        h.later.contains { ["PreToolUse", "PreCompact"].contains($0.event) && $0.at.timeIntervalSince(h.last.at) > 2 } ? HookState(last: h.newest) : h
    }
    if let turn, hook.map({ turn.at > $0.last.at }) ?? true {
        switch turn.kind {
        case .started: return active ? (SessionStatus(.working, "Thinking", since: turn.at), StateRule(nil, "Turn started, from the rollout")) : offline
        case .completed: return quiet(.finished, "Turn completed, from the rollout")
        case .aborted: return quiet(.stopped, "Turn aborted, from the rollout")
        }
    }
    guard let last = hook?.last else { return quiet(.finished, "No turn or hook event") }
    if let label = blockedLabel(last) {
        return active ? (SessionStatus(.needsInput, label, since: last.at), StateRule(nil, "Waits for the user, from the hook")) : offline
    }
    if runningEvents.contains(last.event) {
        return active ? (SessionStatus(.working, runningLabel(last), since: last.at), StateRule(nil, "Running, from the hook")) : offline
    }
    return last.event == "Interrupt" ? quiet(.stopped, "Interrupted, from the hook") : quiet(.finished, "Turn ended, from the hook")
}
