import Foundation

/// What the classifier reads of an Orca chat (spec 2.5.1). It holds no title, question or path, so a wrong-state report
/// can keep all of it.
public struct OrcaSignals: Sendable, Equatable, Codable {
    /// working, blocked (a permission, or a mix), waiting (only questions) or done; nil for a chat known only from an Item.
    public var state: String?
    /// success, failure, cancellation or superseded.
    public var outcome: String?
    public var isMonitoring: Bool
    /// The user has not read the finished turn in Orca.
    public var isUnread: Bool
    /// The Items of the chat in Needs You.
    public var items: Int
    /// When the state began, or the newest question when an Item decides the state.
    public var since: Date

    public init(state: String?, outcome: String? = nil, isMonitoring: Bool = false, isUnread: Bool = false, items: Int = 0, since: Date) {
        (self.state, self.outcome, self.isMonitoring) = (state, outcome, isMonitoring)
        (self.isUnread, self.items, self.since) = (isUnread, items, since)
    }

    /// The chat itself shows a prompt, which wins over its Items.
    public var prompts: Bool { state == "waiting" || state == "blocked" }
}

/// A paired Orca server: another Mac of the user. Nil stands for this Mac wherever a value is optional.
public struct OrcaServer: Sendable, Hashable {
    /// The name the user gave it.
    public let name: String
    /// What `--environment` takes: the name, or the id when the name is not enough.
    public let on: String

    public init(name: String, on: String) { (self.name, self.on) = (name, on) }

    static let flag = "--environment="
    /// The argument that sends a call to this server.
    public var argument: String { Self.flag + on }

    /// A folder on that Mac, as `mini:/path`: it never reads as a folder of this Mac.
    func folder(_ path: String) -> String { on + ":" + (path.hasPrefix("/") ? "" : "/") + path }
}

/// One chat of the user with an Orca bot, or a running worker that such a chat started.
public struct OrcaChat: Sendable, Equatable {
    /// The id that opens the chat; it stays the same after `/clear`. Only `rowId` is unique: two servers can have one id.
    public let id: String
    public let title: String
    public let bot: String
    /// The bot's home folder, or the bot's name when the folder is not known. For a worker without an Item, its workspace folder.
    public let cwd: String
    /// The id of the bot chat that started this worker; nil for a chat of the user, and for a worker with an Item.
    public let parentId: String?
    /// The Orca workspace of a worker outside a bot home, which `orca bot chats open` refuses; nil for a chat in a bot home.
    public let worktreeId: String?
    /// The Mac of the bot; nil for this one.
    public let server: OrcaServer?
    public let signals: OrcaSignals
    /// The question of the one Item that waits, or its title when it has none. Only for the row: never saved or logged.
    public let ask: String?
    /// The state shows only because a call of Rounds failed (`OrcaMutes`), so it starts no alert.
    public var isMuted = false

    public init(id: String, title: String, bot: String, cwd: String, signals: OrcaSignals, ask: String? = nil,
                parentId: String? = nil, worktreeId: String? = nil, server: OrcaServer? = nil) {
        (self.id, self.title, self.bot, self.cwd, self.signals, self.ask) = (id, title, bot, cwd, signals, ask)
        (self.parentId, self.worktreeId, self.server) = (parentId, worktreeId, server)
    }

    /// `orca:<id>`, or `orca@<server>:<id>` on another Mac.
    public var rowId: String { rowId(of: id) }
    var parentRowId: String? { parentId.map(rowId(of:)) }
    private func rowId(of id: String) -> String { "orca" + (server.map { "@" + $0.on } ?? "") + ":" + id }

    public var status: SessionStatus {
        let status = decideOrca(signals).status
        guard status.state == .needsInput, status.detail.isEmpty, let ask else { return status }
        return SessionStatus(.needsInput, ask, since: status.since)
    }
}

/// A prompt in the chat wins, then an Item that asks (the turn that asked reads done), then the turn itself. A value
/// that Rounds does not know is no evidence of a result, so it is Finished.
public func decideOrca(_ s: OrcaSignals) -> (status: SessionStatus, rule: StateRule) {
    func decided(_ state: SessionState, _ rule: String, _ detail: String = "") -> (SessionStatus, StateRule) {
        (SessionStatus(state, detail, since: s.since), StateRule(nil, rule))
    }
    if s.state == "waiting" { return decided(.needsInput, "Waits for an answer", "Question") }
    if s.state == "blocked" { return decided(.needsInput, "Waits for a permission or an answer", "Permission or question") }
    if s.items > 0 { return decided(.needsInput, "Item in Needs You", s.items == 1 ? "" : "\(s.items) questions") }
    if s.state == "working" { return s.isMonitoring ? decided(.background, "Monitors") : decided(.working, "In a turn") }
    guard s.state == "done" else { return decided(.finished, "Orca state not known") }
    return switch s.outcome {
    case "failure": decided(.failed, "Turn failed")
    case "cancellation": decided(.stopped, "Turn stopped")
    case "success" where s.isUnread: decided(.ready, "Finished turn, not read")
    default: decided(.finished, "Finished turn")
    }
}

// MARK: - Replies of the orca command

public enum OrcaReplyError: Error { case notOK, truncated, missingField }

/// The envelope of each reply: `{"ok": true, "result": {...}}`. A list that is cut (`truncated`) is an error, because
/// the rows it leaves out would look finished.
private struct OrcaReply<Result: Decodable>: Decodable {
    let result: Result

    private enum Key: CodingKey { case ok, result, truncated }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        guard try c.decode(Bool.self, forKey: .ok) else { throw OrcaReplyError.notOK }
        if try c.nestedContainer(keyedBy: Key.self, forKey: .result).decodeIfPresent(Bool.self, forKey: .truncated) == true {
            throw OrcaReplyError.truncated
        }
        result = try c.decode(Result.self, forKey: .result)
    }

    static func read(_ json: Data) throws -> Result { try JSONDecoder().decode(Self.self, from: json).result }
}

/// The start of a log line of a call: the command, what it did, its bot and its server.
public func orcaCall(_ arguments: [String], _ did: String) -> String {
    func value(_ flag: String) -> Substring? { arguments.first { $0.hasPrefix(flag) }?.dropFirst(flag.count) }
    return "orca \(arguments.prefix(2).joined(separator: " ")) \(did)" + (value("--bot=").map { " for bot " + $0 } ?? "")
        + (value(OrcaServer.flag).map { " on " + $0 } ?? "")
}

/// The log line of a failed call, with the exit status and the `error.code` of Orca. It leaves out
/// `error.message`, which can hold text of the user.
public func orcaFailure(_ arguments: [String], exit: Int32?, reply: Data) -> String {
    struct Reply: Decodable {
        struct Failure: Decodable { let code: String }
        let error: Failure
    }
    let code = (try? JSONDecoder().decode(Reply.self, from: reply)).map { ", " + $0.error.code } ?? ""
    return "\(orcaCall(arguments, "failed")): exit \(exit ?? -1)\(code)"
}

/// A worker at work, also while it waits.
private func orcaRuns(_ state: String?) -> Bool { ["working", "waiting", "blocked"].contains(state) }

private func date(ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

/// `orca worktree ps --json`: the user's chats in the bot homes of the Mac that answers (it calls itself `local`), the
/// folder of each bot home, and the workers on that Mac. The reply also holds prompts and replies; only the fields below are read.
public struct OrcaHomes: Sendable, Equatable {
    struct Chat: Sendable, Equatable {
        let id: String, title: String?
        /// Nil for a worker outside a bot home: its row takes the bot of its parent.
        let bot: String?
        let cwd: String
        let parentId: String?, worktreeId: String?
        /// Orca lists the chat in its agent list.
        let isListed: Bool
        let signals: OrcaSignals
    }

    /// By chat id: `/clear` can leave two entries with one id, and the one with the newest state wins.
    let chats: [String: Chat]
    /// By chat id: the chats another agent started, finished ones too. `parentId` is nil when that agent is not in `chats`.
    let workers: [String: Chat]
    /// Bot name to its home folder.
    public let folders: [String: String]

    public init(json: Data) throws {
        struct Result: Decodable { let worktrees: [Worktree] }
        struct Worktree: Decodable {
            let hostId: String?, botHome: Bool?, bot: String?, path: String?, worktreeId: String?
            let agents: [Agent]?
        }
        struct Agent: Decodable {
            struct Main: Decodable { let outcome: String? }
            struct Activity: Decodable { let listed: Bool?, unread: Bool?, childOf: String?, title: String? }
            let orcaSessionId: String?, paneKey: String?, parentPaneKey: String?, taskTitle: String?, prompt: String?
            let state: String?, workingMode: String?, stateStartedAt: Double?
            let mainAgent: Main?
            let activity: Activity?
        }
        func add(_ a: Agent, id: String, task: String? = nil, bot: String? = nil, cwd: String, parentId: String? = nil, worktreeId: String? = nil,
                 to list: inout [String: Chat]) throws {
            guard let startedAt = a.stateStartedAt else { throw OrcaReplyError.missingField }
            let signals = OrcaSignals(state: a.state ?? "", outcome: a.mainAgent?.outcome, isMonitoring: a.workingMode == "monitoring",
                                      isUnread: a.activity?.unread == true, since: date(ms: startedAt))
            if let other = list[id], other.signals.since >= signals.since { return }
            // The title in Orca's own list. `conversationName` is always the bot's name here. A chat with no name yet has
            // its prompt as title, without the files at its start; the History file keeps titles, so that is no title.
            let shown = (a.activity?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isPrompt = (a.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(shown)
            let task = (task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = !task.isEmpty ? task : shown.isEmpty || isPrompt ? nil : shown
            list[id] = Chat(id: id, title: title, bot: bot, cwd: cwd, parentId: parentId, worktreeId: worktreeId,
                            isListed: a.activity?.listed == true, signals: signals)
        }
        var chats: [String: Chat] = [:], workers: [String: Chat] = [:], folders: [String: String] = [:]
        // Pane to bot chat id, also for entries from before `/clear`: a worker can name one.
        var panes: [String: String] = [:]
        let local = try OrcaReply<Result>.read(json).worktrees.filter { $0.hostId == "local" }
        for home in local where home.botHome == true {
            guard let bot = home.bot, let path = home.path else { throw OrcaReplyError.missingField }
            folders[bot] = path
            for a in home.agents ?? [] {
                guard let id = a.orcaSessionId, (a.parentPaneKey ?? "").isEmpty, (a.activity?.childOf ?? "").isEmpty else { continue }
                if let pane = a.paneKey { panes[pane] = id }
                try add(a, id: id, bot: bot, cwd: path, to: &chats)
            }
        }
        for tree in local {
            for a in tree.agents ?? [] {
                guard let id = a.orcaSessionId, let parent = a.parentPaneKey, !parent.isEmpty else { continue }
                let parentId = panes[parent], isHome = tree.botHome == true
                do {
                    guard let path = tree.path, isHome || tree.worktreeId != nil else { throw OrcaReplyError.missingField }
                    try add(a, id: id, task: a.taskTitle, bot: isHome ? tree.bot : nil, cwd: path, parentId: parentId, worktreeId: isHome ? nil : tree.worktreeId, to: &workers)
                } catch {
                    // One worker with a missing field must not drop the rows of all chats.
                }
            }
        }
        (self.chats, self.workers, self.folders) = (chats, workers, folders)
    }
}

/// `orca bot list --json`: the names of the bots on this Mac (nil) and on each paired server.
public struct OrcaBots: Sendable, Equatable {
    public let names: [OrcaServer?: [String]]
    /// The names of the servers that did not answer Orca. The list has none of their bots.
    public let unreachable: Set<String>

    public init(json: Data) throws {
        struct Result: Decodable { let bots: [Bot], unreachable: [Server]? }
        struct Bot: Decodable { let name: String, server: Server? }
        struct Server: Decodable { let name: String?, on: String? }
        let result = try OrcaReply<Result>.read(json)
        var names: [OrcaServer?: [String]] = [.none: []]
        for bot in result.bots {
            guard let server = bot.server else { names[.none, default: []].append(bot.name); continue }
            // No bot of another Mac may pass for one of this Mac.
            guard let name = server.name, let on = server.on else { continue }
            names[OrcaServer(name: name, on: on), default: []].append(bot.name)
        }
        (self.names, unreachable) = (names, Set((result.unreachable ?? []).compactMap(\.name)))
    }
}

/// One Item of a bot that waits for the user in a chat.
public struct OrcaItem: Sendable, Equatable {
    let chatId: String
    let chatTitle: String?
    /// The question, or the title of an Item with none, as one line of 60 characters at most.
    let ask: String
    let snoozedUntil: Date?
    let lastActivityAt: Date
    /// The question's id, or the Item's when it has no question: a new one is a new wait.
    let key: String
}

/// `orca bot item list --status needs_you --json`. The command is hidden in Orca, so a reply with no `items` is an
/// error, never zero Items.
public func parseOrcaItems(_ json: Data) throws -> [OrcaItem] {
    struct Result: Decodable { let items: [Item], nextCursor: String? }
    struct Item: Decodable {
        struct Chat: Decodable { let id: String, title: String? }
        struct Question: Decodable { let eventId: String, text: String }
        let uid: String, title: String, status: String
        let chat: Chat?
        let question: Question?
        let snoozedUntil: Double?, lastActivityAt: Double
    }
    let result = try OrcaReply<Result>.read(json)
    // This list has no `truncated`: a cursor says that more Items follow.
    guard result.nextCursor == nil else { throw OrcaReplyError.truncated }
    return result.items.compactMap { i in
        // An Item with no chat has nothing to open.
        guard i.status == "needs_you", let chat = i.chat else { return nil }
        let text = [i.question?.text ?? "", i.title].map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.first { !$0.isEmpty } ?? ""
        return OrcaItem(chatId: chat.id, chatTitle: chat.title, ask: text.count > 60 ? text.prefix(59) + "…" : text, snoozedUntil: i.snoozedUntil.map(date),
                        lastActivityAt: date(ms: i.lastActivityAt), key: i.question?.eventId ?? i.uid)
    }
}

/// The reply of `orca bot chats open --focus --json` confirms that Orca shows the chat. `sessionId` is not compared:
/// it changes after `/clear`.
public func orcaOpened(_ json: Data, chatId: String) -> Bool {
    struct Result: Decodable { let chatId: String, focused: Bool }
    guard let result = try? OrcaReply<Result>.read(json) else { return false }
    return result.chatId == chatId && result.focused
}

/// The reply of `orca worktree activate --json` confirms that Orca shows the workspace of a worker. `activated` is true
/// also when Orca has no window to show it in.
public func orcaActivated(_ json: Data, worktreeId: String) -> Bool {
    struct Result: Decodable { let worktreeId: String, activated: Bool, hostWindow: String? }
    guard let result = try? OrcaReply<Result>.read(json) else { return false }
    return result.worktreeId == worktreeId && result.activated && result.hostWindow == "requested"
}

// MARK: - Rows

/// Each question's time: the Item's last activity when Rounds first saw it, or the end of its snooze when that is later.
/// Orca gives no question time, and later comments must not ring again. The times stay through failed calls and Orca restarts.
public struct OrcaAskTimes: Sendable, Equatable {
    private struct Ask: Equatable { let since: Date, snoozedUntil: Date? }
    private var asks: [String: [String: Ask]] = [:]

    public init() {}

    /// Call only with a good reply of the bot: the questions that are not in it are forgotten.
    public mutating func update(bot: String, _ items: [OrcaItem], now: Date) {
        asks[bot] = Dictionary(items.map { ($0.key, Ask(since: since(bot: bot, $0, now: now), snoozedUntil: $0.snoozedUntil)) }) { first, _ in first }
    }

    func since(bot: String, _ item: OrcaItem, now: Date) -> Date {
        let old = asks[bot]?[item.key]
        // The last reply had the snooze when Orca clears it at its end.
        let woke = [old?.snoozedUntil, item.snoozedUntil].compactMap { $0 }.filter { $0 <= now }.max() ?? .distantPast
        return max(old?.since ?? item.lastActivityAt, woke)
    }
}

/// The rows: the listed chats, the chats that wait, the chats with a worker at work, and the chats with an Item in Needs You, which `worktree ps` often
/// does not list. The Items of one chat are one row. Without a prompt, it takes the newest question's time, so a new
/// question rings again. An Item is an explicit question to the user, so it makes a row also when its chat is a
/// worker's or is outside a bot home. Any other worker is a row only while it runs, under the chat that started it.
/// All of it comes from one Mac, `server`.
public func joinOrca(_ homes: OrcaHomes?, items: [String: [OrcaItem]], times: OrcaAskTimes, now: Date, server: OrcaServer? = nil) -> [OrcaChat] {
    var asks: [String: [(bot: String, item: OrcaItem, since: Date)]] = [:]
    for (bot, list) in items.sorted(by: { $0.key < $1.key }) {
        for item in list where item.snoozedUntil.map({ $0 <= now }) ?? true {
            asks[item.chatId, default: []].append((bot, item, times.since(bot: bot, item, now: now)))
        }
    }
    func chat(_ id: String, title: String, bot: String, cwd: String, _ signals: OrcaSignals,
              parentId: String? = nil, worktreeId: String? = nil) -> OrcaChat {
        var signals = signals
        let asks = asks[id] ?? []
        signals.items = asks.count
        if !signals.prompts, let newest = asks.map(\.since).max() { signals.since = newest }
        return OrcaChat(id: id, title: title, bot: bot, cwd: server?.folder(cwd) ?? cwd, signals: signals, ask: asks.count == 1 ? asks[0].item.ask : nil,
                        parentId: parentId, worktreeId: worktreeId, server: server)
    }
    let chats = homes?.chats ?? [:]
    func itemTitle(_ id: String) -> String? { asks[id]?.compactMap(\.item.chatTitle).first { !$0.isEmpty } }
    let workers = homes?.workers ?? [:]
    let atWork = workers.values.filter { orcaRuns($0.signals.state) && asks[$0.id] == nil && chats[$0.id] == nil }
    let parents = Set(atWork.compactMap(\.parentId))
    let listed = chats.values.filter { $0.isListed || $0.signals.prompts || asks[$0.id] != nil || parents.contains($0.id) }.compactMap { c in
        var signals = c.signals
        // The user is done with the result of a chat that Orca does not list, so an old failure must not alert again.
        if !c.isListed { signals.outcome = nil }
        return c.bot.map { chat(c.id, title: c.title ?? itemTitle(c.id) ?? $0, bot: $0, cwd: c.cwd, signals) }
    }
    let bots = Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0.bot) })
    let running = atWork.compactMap { w in
        w.parentId.flatMap { bots[$0] }.map {
            chat(w.id, title: w.title ?? w.bot ?? $0, bot: w.bot ?? $0, cwd: w.cwd, w.signals, parentId: w.parentId, worktreeId: w.worktreeId)
        }
    }
    let itemOnly = asks.filter { chats[$0.key] == nil }.map { id, asks in
        let bot = asks[0].bot
        return chat(id, title: itemTitle(id) ?? bot, bot: bot, cwd: homes?.folders[bot] ?? bot, OrcaSignals(state: nil, since: asks[0].since),
                    worktreeId: workers[id]?.worktreeId)
    }
    return (listed + running + itemOnly).sorted { $0.id < $1.id }
}

/// When the old value of a failed call is dropped, a chat can fall back to its other state: from its Item to a failed
/// turn, or from its prompt to its Item. That is no news for the user, so the row is muted while it shows that state,
/// until the call recovers: what still waits then is true.
public struct OrcaMutes {
    private var muted: [String: (status: SessionStatus, call: AnyHashable)] = [:]

    public init() {}

    /// `dropped`: the call whose value was dropped since `before`, the rows of the last report. It mutes only rows of its
    /// own Mac, `server`: a row of another Mac that changed at the same time has news.
    public mutating func apply(to chats: [OrcaChat], before: [OrcaChat], dropped: AnyHashable? = nil, of server: OrcaServer? = nil) -> [OrcaChat] {
        let old = Dictionary(before.map { ($0.rowId, $0.status) }) { first, _ in first }
        return chats.map { chat in
            if let dropped, chat.server == server, let status = old[chat.rowId], status != chat.status { mute(chat, until: dropped) }
            if muted[chat.rowId]?.status != chat.status { muted[chat.rowId] = nil }
            var chat = chat
            chat.isMuted = muted[chat.rowId] != nil
            return chat
        }
    }

    /// Mutes the row while it shows this state, until a good reply of `call`.
    public mutating func mute(_ chat: OrcaChat, until call: AnyHashable) { muted[chat.rowId] = (chat.status, call) }

    public mutating func recovered(_ call: AnyHashable) { muted = muted.filter { $0.value.call != call } }
}

// MARK: - Polling

/// One polled call: its last good value and when it runs again. A call that fails keeps the value for 60 s from the
/// last good reply and waits 10, 20, 40, then 60 s.
public struct OrcaPoll<Value: Sendable>: Sendable {
    public private(set) var value: Value?
    public private(set) var failures = 0
    private let interval: TimeInterval
    private var lastGood = Date.distantPast
    public private(set) var due = Date.distantPast

    public init(every interval: TimeInterval) { self.interval = interval }

    /// A timer can fire a little early, so a call due within 1 s runs now.
    public func isDue(_ now: Date) -> Bool { due <= now.addingTimeInterval(1) }

    public mutating func makeDue() { due = .distantPast }
    public mutating func started(at now: Date) { due = now.addingTimeInterval(interval) }
    public mutating func succeeded(_ value: Value, at now: Date) { (self.value, failures, lastGood) = (value, 0, now) }

    public mutating func failed(at now: Date) {
        failures += 1
        due = now.addingTimeInterval(min(10 * pow(2, Double(failures - 1)), 60))
    }

    /// True when it drops the value now.
    public mutating func expire(at now: Date) -> Bool {
        guard value != nil, failures > 0, now.timeIntervalSince(lastGood) >= 60 else { return false }
        value = nil
        return true
    }
}
