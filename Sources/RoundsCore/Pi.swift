import Foundation

/// One pi session (spec 2.7), from its session file `~/.pi/agent/sessions/--<cwd>--/<time>_<id>.jsonl`.
public struct PiSession: Sendable, Equatable {
    public let id: String
    /// The session file: the row id and the key herdr reports for the same session.
    public let path: String
    public let cwd: String
    /// The session file of the session this one was forked or cloned from.
    public let parentPath: String?
    /// The session name, else the first line of the first prompt, else the folder.
    public let title: String
    /// `title` is text of the first prompt.
    public let titleIsPrompt: Bool
    public let updatedAt: Date
    /// The last turn edge in the file: the state when no extension reports one.
    public let turn: PiTurn?
    /// The tickets the first prompt names.
    public let ticketRefs: [TicketRef]

    public init(id: String, path: String, cwd: String, parentPath: String?, title: String, updatedAt: Date, turn: PiTurn?, ticketRefs: [TicketRef] = [],
                titleIsPrompt: Bool = false) {
        self.titleIsPrompt = titleIsPrompt
        (self.id, self.path, self.cwd, self.parentPath, self.title, self.updatedAt, self.turn, self.ticketRefs) = (id, path, cwd, parentPath, title, updatedAt, turn, ticketRefs)
    }

    /// An acp_delegate run (`isPiDelegate`): a subagent, not a session of the user's own.
    public var isDelegate: Bool { isPiDelegate(path) }

    /// The session with `parent` as the session that started it (an acp_delegate run has no `parentSession`).
    public func started(by parent: String?) -> PiSession {
        PiSession(id: id, path: path, cwd: cwd, parentPath: parent, title: title, updatedAt: updatedAt, turn: turn, ticketRefs: ticketRefs,
                  titleIsPrompt: titleIsPrompt)
    }
}

/// billion-context's `acp_delegate` tool starts a fresh pi for one task, with its session file in
/// `$TMPDIR/acp-delegate`, outside the sessions folder (spec 2.7).
public func isPiDelegate(_ path: String) -> Bool {
    URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent == "acp-delegate"
}

/// The acp_delegate runs that a pi process runs now (`live`, from `livePiSessions`), by session file, each with the
/// session file of the pi that started it: the live session whose pid is the run's parent pid; nil when none is.
public func livePiDelegates(_ states: [String: PiState], live: Set<String>, parent: (Int32) -> Int32?) -> [String: String?] {
    let running = states.filter { live.contains($0.key) }.values
    let byPid = Dictionary(running.map { ($0.pid, $0.sessionPath) }) { a, _ in a }
    return Dictionary(running.filter { isPiDelegate($0.sessionPath) }.map { s in (s.sessionPath, parent(s.pid).flatMap { byPid[$0] }) }) { a, _ in a }
}

/// What the last message in a session file says.
public struct PiTurn: Sendable, Equatable {
    public enum Kind: String, Sendable { case working, done, error, stopped }
    public let kind: Kind
    public let detail: String
    public let at: Date

    public init(kind: Kind, detail: String = "", at: Date) {
        (self.kind, self.detail, self.at) = (kind, detail, at)
    }
}

/// Decodes a session file, or its first and last bytes (see `readPiSession`): the header line, the first prompt, the
/// last session name and the last message. Only those lines are decoded; replies and the system prompt can be large.
public func parsePiSession(_ data: Data, path: String, updatedAt: Date) -> PiSession? {
    let marks = [#""role":"user""#, #""role":"assistant""#, #""role":"toolResult""#, #""type":"session_info""#].map { Array($0.utf8) }
    // Byte search with memchr and memmem, and few decodes: decoding every line takes most of a second on 300 files.
    var first: Range<Int>?, lines: [(range: Range<Int>, mark: Int)] = []
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        guard let base = raw.baseAddress else { return }
        var start = 0
        while start < raw.count {
            let end = memchr(base + start, Int32(UInt8(ascii: "\n")), raw.count - start).map { base.distance(to: $0) } ?? raw.count
            if first == nil { first = start..<end }
            else if let mark = marks.firstIndex(where: { memmem(base + start, min(240, end - start), $0, $0.count) != nil }) {
                lines.append((start..<end, mark))
            }
            start = end + 1
        }
    }
    func json(_ r: Range<Int>) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data.subdata(in: data.startIndex + r.lowerBound..<data.startIndex + r.upperBound))) as? [String: Any]
    }
    guard let header = first.flatMap(json), header["type"] as? String == "session", let id = header["id"] as? String,
          let cwd = header["cwd"] as? String else { return nil }
    let promptText = lines.lazy.filter { $0.mark == 0 }.compactMap { json($0.range)?["message"] as? [String: Any] }
        .first { $0["role"] as? String == "user" }.map { piText($0["content"]) }
    let prompt = promptText.flatMap(firstLine)
    let name = lines.last { $0.mark == 3 }.flatMap { json($0.range)?["name"] as? String }.flatMap { $0.isEmpty ? nil : $0 }
    let turn = lines.last { $0.mark < 3 }.flatMap { line -> PiTurn? in
        guard let entry = json(line.range), let message = entry["message"] as? [String: Any],
              let at = (entry["timestamp"] as? String).flatMap(piDate) else { return nil }
        return switch (message["role"] as? String, message["stopReason"] as? String) {
        case ("assistant", "stop"): PiTurn(kind: .done, at: at)
        case ("assistant", "error"): PiTurn(kind: .error, detail: firstLine(message["errorMessage"] as? String ?? "") ?? "", at: at)
        case ("assistant", "aborted"): PiTurn(kind: .stopped, at: at)
        default: PiTurn(kind: .working, at: at)
        }
    }
    let title = name ?? prompt ?? URL(fileURLWithPath: cwd).lastPathComponent
    return PiSession(id: id, path: path, cwd: cwd, parentPath: (header["parentSession"] as? String).map(sessionFilePath), title: title,
                     updatedAt: updatedAt, turn: turn, ticketRefs: promptText.map { ticketRefs(inPrompt: $0) } ?? [], titleIsPrompt: name == nil && prompt != nil)
}

/// A session file path as the folder listing spells it. pi names the session folder after the cwd as typed, so herdr,
/// the extension and a fork's header can spell "evermark" a folder that is "Evermark" on disk, and the file system
/// ignores letter case; the path with the disk's letter case (and no symlinks) is the one Rounds compares.
public func sessionFilePath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}

/// A whole small file; of a large one the first `head` bytes (the header and the first prompt) and the last `tail`
/// bytes, each cut to whole lines.
public func readPiSession(_ url: URL, head: Int = 262_144, tail: Int = 65_536) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil,
          let start = try? handle.read(upToCount: head) else { return nil }
    guard size > UInt64(head + tail) else { return start + ((try? handle.readToEnd()) ?? Data()) }
    let whole = start.lastIndex(of: UInt8(ascii: "\n")).map { start[...$0] } ?? Data()
    return whole + readTail(url, maxBytes: tail)
}

private func piText(_ content: Any?) -> String {
    if let text = content as? String { return text }
    return (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
}

private func firstLine(_ text: String) -> String? {
    let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return line.isEmpty ? nil : String(line.prefix(120))
}

private func piDate(_ stamp: String) -> Date? {
    (try? Date(stamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try? Date(stamp, strategy: .iso8601))
}

/// The state the Rounds pi extension (`Resources/rounds-pi.ts`) last wrote for a session: one line,
/// `<unix ms>\t<state>\t<detail>\t<pid>\t<session file>`.
public struct PiState: Sendable, Equatable {
    public let at: Date
    /// pi's program status: working, blocked, done, error, stopped or idle.
    public let state: String
    public let detail: String
    public let pid: Int32
    public let sessionPath: String

    public init(at: Date, state: String, detail: String, pid: Int32, sessionPath: String) {
        (self.at, self.state, self.detail, self.pid, self.sessionPath) = (at, state, detail, pid, sessionPath)
    }

    public init?(_ contents: String) {
        let f = contents.trimmingCharacters(in: .newlines).split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count == 5, let ms = Int64(f[0]), !f[1].isEmpty, let pid = Int32(f[3]), !f[4].isEmpty else { return nil }
        self.init(at: Date(timeIntervalSince1970: Double(ms) / 1000), state: String(f[1]), detail: String(f[2]), pid: pid, sessionPath: sessionFilePath(String(f[4])))
    }
}

/// `~/Library/Application Support/Rounds/pi`: the folder the pi extension writes to.
public func piStateDirectory() -> URL {
    hookStateDirectory().deletingLastPathComponent().appending(path: "pi")
}

/// The sessions that a running pi process runs now, by session id: of the lines that name a running pid, the newest.
/// After /new or /resume the process runs another session, and the session it left keeps a line with the same pid.
public func livePiSessions(_ states: [String: PiState], running: (Int32) -> Bool) -> Set<String> {
    let newest = Dictionary(states.map { ($0.value.pid, $0) }) { $0.value.at >= $1.value.at ? $0 : $1 }
    return Set(newest.values.filter { running($0.value.pid) }.map(\.key))
}

/// A pi session's state: the newer of the extension's state and the last message in the session file. `live`: a pi
/// process runs the session (`livePiSessions`); without one the session is closed (its herdr pane or terminal closed,
/// or pi quit) and gets no row, like an archived Claude session (decided 2026-11-03). `aged`: quiet for the Aged
/// time, so not Working, and a wait (Needs input, Failed), which never ages, is Offline, not in Last Call for ever.
public func classifyPi(_ session: PiSession, state: PiState?, live: Bool, aged: Bool = false) -> SessionStatus {
    decidePi(session, state: state, live: live, aged: aged).status
}

/// `classifyPi` with the rule that decided the state (spec 3.4).
func decidePi(_ session: PiSession, state: PiState?, live: Bool, aged: Bool) -> (status: SessionStatus, rule: StateRule) {
    func quiet(_ s: SessionState, _ rule: String) -> (status: SessionStatus, rule: StateRule) {
        (SessionStatus(s, since: session.updatedAt), StateRule(nil, rule))
    }
    guard live else { return (SessionStatus(.finished, since: session.updatedAt, group: .hidden), StateRule(nil, "Closed, no pi process")) }
    let active = !aged, agedWait = quiet(.offline, "A wait quiet for the Aged time")
    if let turn = session.turn, state.map({ turn.at > $0.at }) ?? true {
        let rule = StateRule(nil, "Last message in the session file")
        switch turn.kind {
        case .working: return active ? (SessionStatus(.working, since: turn.at), rule) : quiet(.offline, "Quiet for the Aged time")
        case .done: return quiet(.finished, rule.name)
        case .error: return active ? (SessionStatus(.failed, turn.detail, since: turn.at), rule) : agedWait
        case .stopped: return quiet(.stopped, rule.name)
        }
    }
    guard let state else { return quiet(.finished, "No extension state") }
    let rule = StateRule(nil, "Extension state")
    switch state.state {
    case "blocked": return active ? (SessionStatus(.needsInput, state.detail, since: state.at), rule) : agedWait
    case "working": return active ? (SessionStatus(.working, state.detail, since: state.at), rule) : quiet(.offline, "Quiet for the Aged time")
    case "error": return active ? (SessionStatus(.failed, state.detail, since: state.at), rule) : agedWait
    case "stopped": return (SessionStatus(.stopped, since: state.at), rule)
    case "idle": return quiet(.finished, rule.name)
    default: return (SessionStatus(.finished, since: state.at), rule)
    }
}
