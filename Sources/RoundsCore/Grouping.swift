import Foundation

/// One list row: a Claude desktop session, a herdr agent, a Codex thread, a pi session or an Orca chat, with the
/// fields all share.
public struct SessionRow: Sendable, Equatable, Identifiable {
    public enum Source: Sendable, Equatable {
        case claude(DesktopSession)
        case herdr(HerdrAgent)
        case codex(CodexThread)
        case pi(PiSession)
        case orca(OrcaChat)
    }

    public let source: Source
    /// The group is the classifier's, or where `LastCallRule` puts the row (`group`).
    public internal(set) var status: SessionStatus
    public let id: String
    /// A child's title can change under its parent (`group`).
    public internal(set) var title: String
    public let cwd: String
    public let branch: String?
    public let pullRequests: [PullRequestLink]
    /// Claude: the desktop's last activity. herdr: the last state change. Codex: the thread's last update. pi: the
    /// session file's last change. Orca: when the state began.
    public let lastActivityAt: Date
    /// The row id of the session that started this one (a side session, fork or subagent); nil for a session of its own.
    public internal(set) var parentId: String?
    /// The owning Claude session of a Bartender, used for disclosure, counts and opening.
    public private(set) var bouncerId: String?
    /// The user opened the session since its current state began (`group`): from Rounds, or in Claude desktop.
    public internal(set) var isSeen = false
    /// Child sessions shown under this row (`group`), in status order.
    public internal(set) var children: [SessionRow] = []
    /// Under a status filter, a row that does not match itself but has matching children only names their parent.
    public internal(set) var isContext = false
    /// A child that works in its own folder (a worktree), not in its parent's folder: isolated, else direct (`group`).
    public internal(set) var isIsolated = false
    /// The tickets of the session; the app sets them before `group`, which drops from a child those its parent shows.
    public var tickets: [Ticket] = []
    /// The subagents at work that made a result Background (`group`); 0 when the state is the classifier's.
    public internal(set) var subAgentsAtWork = 0
    /// The Barbacks of a working Bartender (`liveSubagents`); the app sets them, 0 for other rows.
    public var barbacks = 0

    public init(session: DesktopSession, status: SessionStatus) {
        (source, self.status, id, title, cwd) = (.claude(session), status, session.id, session.title, session.cwd)
        (branch, pullRequests, lastActivityAt) = (session.branch, session.pullRequests, session.lastActivityAt)
        parentId = session.spawnedFrom?.sessionId
        if session.spawnedFrom?.userFork == false, session.isBartender { bouncerId = parentId }
    }

    public init(agent: HerdrAgent, status: SessionStatus) {
        (source, self.status, id, title, cwd) = (.herdr(agent), status, agent.id, agent.title, agent.cwd)
        (branch, pullRequests, lastActivityAt, parentId) = (nil, [], status.since, agent.parentId)
    }

    public init(thread: CodexThread, status: SessionStatus) {
        (source, self.status, id, title, cwd) = (.codex(thread), status, "codex:" + thread.id, thread.title, thread.cwd)
        (branch, pullRequests, lastActivityAt, parentId) = (thread.branch, [], thread.updatedAt, thread.parentId.map { "codex:" + $0 })
    }

    public init(pi session: PiSession, status: SessionStatus) {
        (source, self.status, id, title, cwd) = (.pi(session), status, "pi:" + session.path, session.title, session.cwd)
        (branch, pullRequests, lastActivityAt, parentId) = (nil, [], session.updatedAt, session.parentPath.map { "pi:" + $0 })
    }

    public init(orca chat: OrcaChat) {
        (source, status, id, title, cwd) = (.orca(chat), chat.status, "orca:" + chat.id, chat.title, chat.cwd)
        (branch, pullRequests, lastActivityAt, parentId) = (nil, [], chat.signals.since, chat.parentId.map { "orca:" + $0 })
    }

    /// The Claude desktop session, for Claude rows.
    public var session: DesktopSession? {
        if case .claude(let s) = source { s } else { nil }
    }

    /// The Orca chat, for Orca rows. No data of such a row goes to another service (tickets, push).
    public var orcaChat: OrcaChat? {
        if case .orca(let chat) = source { chat } else { nil }
    }

    /// The title is text of the user's prompt (a Codex thread or pi session with no name), so it stays on this Mac.
    public var titleIsPrompt: Bool {
        switch source {
        case .codex(let t): t.titleIsPrompt
        case .pi(let s): s.titleIsPrompt
        case .claude, .herdr, .orca: false
        }
    }

    public var openId: String { bouncerId ?? id }
    public var hasBartenders: Bool { children.contains { $0.bouncerId == id } }

    /// The pill and filters count a Bouncer pool once, in its most urgent visible group.
    fileprivate var bartenderGroup: StatusGroup?
    public var countedGroup: StatusGroup { bartenderGroup ?? status.group }

    public var withChildren: [SessionRow] { [self] + children }

    /// A child that another agent started to do part of its work (Codex, herdr, a pi acp_delegate run, which is one
    /// also when its parent is not found, a worker of an Orca bot chat, a Bouncer mode Bartender). Other Claude side
    /// sessions and forks, and pi forks, are the user's own work.
    public var isSubAgent: Bool {
        switch source {
        case .codex, .herdr, .orca: parentId != nil
        case .pi(let s): s.isDelegate
        case .claude: bouncerId != nil
        }
    }

    /// A pi session that runs in herdr shows once, as its herdr agent (spec 2.7), so a pi child of it (a fork, an
    /// acp_delegate run) goes under that agent's row (`herdr:` + session file).
    public func underHerdr(_ shown: Set<String>) -> SessionRow {
        guard case .pi(let s) = source, let parent = s.parentPath, shown.contains(parent) else { return self }
        var r = self
        r.parentId = "herdr:" + parent
        return r
    }

    /// The list group of the row with its children: the most urgent of their groups.
    public var listGroup: StatusGroup { children.map(\.status.group).reduce(countedGroup) { $1.rawValue < $0.rawValue ? $1 : $0 } }

    /// A side session or fork that kept its parent's title shows as "Fork", or as the title it was started with.
    func titled(under parent: SessionRow) -> SessionRow {
        guard let from = session?.spawnedFrom, title == parent.title else { return self }
        var r = self
        r.title = from.userFork || from.title.isEmpty ? "Fork" : from.title
        return r
    }
}

/// The user's local marks (Rounds only; Claude desktop is never changed).
public struct SessionMarks: Codable, Equatable, Sendable {
    /// Session id to the time it was marked done. Done hides a session until it has newer activity.
    public private(set) var done: [String: Date] = [:]
    /// Hidden sessions show only in search, until unhidden.
    public private(set) var hidden: Set<String> = []
    /// Sessions the user starred in Rounds (any source); a Claude session can also carry Claude desktop's own star.
    public private(set) var starred: Set<String> = []
    /// Session id to the time the user last opened it from Rounds.
    public private(set) var seen: [String: Date] = [:]

    public init() {}

    /// Marks saved before a field existed load with that field empty.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        done = try c.decodeIfPresent([String: Date].self, forKey: .done) ?? [:]
        hidden = try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? []
        starred = try c.decodeIfPresent(Set<String>.self, forKey: .starred) ?? []
        seen = try c.decodeIfPresent([String: Date].self, forKey: .seen) ?? [:]
    }

    public mutating func markDone(_ id: String, at date: Date) { done[id] = date }
    public mutating func hide(_ id: String) { hidden.insert(id) }
    public mutating func unhide(_ id: String) { hidden.remove(id) }
    public mutating func toggleStar(_ id: String) { if starred.remove(id) == nil { starred.insert(id) } }
    public func isStarred(_ r: SessionRow) -> Bool { starred.contains(r.id) || r.session?.isStarred == true }
    public mutating func markSeen(_ id: String, at date: Date) { seen[id] = date }
    /// Opened, here or in Claude desktop, since the current state began; a new wait makes the session unseen again. A
    /// result of an Orca chat is also seen once the user read it in Orca.
    public func isSeen(_ r: SessionRow) -> Bool {
        if let chat = r.orcaChat, [.ready, .finished, .stopped].contains(r.status.state), !chat.signals.isUnread { return true }
        return [seen[r.openId], seen[r.id], r.session?.lastFocusedAt].compactMap { $0 }.contains { $0 >= r.status.since }
    }

    public func isDone(_ r: SessionRow) -> Bool { done[r.id].map { r.lastActivityAt <= $0 } ?? false }
}

public struct GroupedSessions: Sendable, Equatable {
    /// Starred rows, whatever their state; they show in every filter (spec 3.2).
    public var starred: [SessionRow] = []
    public var yourTurn: [SessionRow] = []
    public var running: [SessionRow] = []
    public var quiet: [SessionRow] = []
    public var older: [SessionRow] = []
    public var hidden: [SessionRow] = []

    public init() {}

    /// Every listed session, including individual Bartenders.
    public var sessions: [SessionRow] { (starred + yourTurn + running + quiet).flatMap(\.withChildren) }
    /// Rows counted by the pill and tiles. Other consumers, including history, still receive each session.
    public var countedSessions: [SessionRow] {
        (starred + yourTurn + running + quiet).flatMap { row in
            [row] + row.children.filter { $0.bouncerId != row.id }
        }
    }

    /// Every row of every group, children too: what the window can show.
    public var all: [SessionRow] { (starred + yourTurn + running + quiet + older + hidden).flatMap(\.withChildren) }
    /// Last Call sessions: the pill and the Last Call tile show this one number (spec 5.7).
    public var lastCallCount: Int { countedSessions.count { $0.countedGroup == .yourTurn } }
    private func countAlerts(where matches: (SessionRow) -> Bool) -> Int {
        Set(sessions.compactMap { $0.status.group == .yourTurn && matches($0) ? $0.openId : nil }).count
    }

    /// The waits among them (Needs input, Failed): the pill is orange while one waits, else green for the results.
    public var waitCount: Int { countAlerts { $0.status.state.waits } }
    /// The Failed ones: the pill is red, over orange.
    public var failedCount: Int { countAlerts { $0.status.state == .failed } }
    /// The waits the user has not opened since they began: only these make the pill ring.
    public var unseenWaitCount: Int { countAlerts { $0.status.state.waits && !$0.isSeen } }
}

/// What Last Call counts and when a session is Older (Settings > Filters; spec 3.2, decided 2026-10-30). Last Call
/// holds what needs the user, in one of the `counted` states: a wait (Needs input, Failed) until the agent goes on, and a result
/// until the user opens it. A subagent (Codex, herdr, a pi acp_delegate run, an Orca worker) counts only with
/// `subAgents`: the agent that started it handles its result and asks the user itself. Out of Last Call, Needs input
/// is Running (its work waits to go on) and the rest Quiet. A row with no activity for `agedHours` is Older, unless it
/// runs or waits. A result of an Orca chat never goes to Last Call.
public struct LastCallRule: Sendable, Equatable {
    public static let counted: [SessionState] = [.needsInput, .failed, .ready, .finished, .stopped]
    public var subAgents = false
    public var agedHours = 24
    public var agedAfter: TimeInterval { TimeInterval(agedHours) * 3600 }

    public init() {}

    func place(_ r: SessionRow, seen: Bool, now: Date) -> SessionRow {
        let s = r.status
        guard s.group != .hidden else { return r }
        let waiting = s.state.waits, runs = s.state.group == .running
        // Bots finish many turns that nobody waits for; in Last Call they would hide what needs the user.
        let quietResult = r.orcaChat != nil && !waiting
        let group: StatusGroup = if !waiting && !runs && now.timeIntervalSince(r.lastActivityAt) > agedAfter { .older }
            else if Self.counted.contains(s.state) && (!r.isSubAgent || subAgents) && (!seen || waiting) && !quietResult { .yourTurn }
            else if runs || s.state == .needsInput { .running }
            else { .quiet }
        var placed = r
        placed.status = SessionStatus(s.state, s.detail, since: s.since, group: group, tasks: s.tasks)
        return placed
    }
}

/// Spec 3.2 order. Older, done and hidden rows show only when searching (older ones also with `includeOlder`, for the
/// Older filter); hidden rows in their own group. A child session goes under its root session when that session is
/// listed, and the row takes the most urgent group of the two; else the child is a row of its own (a Bartender or an
/// Orca worker is then no row).
/// `trackSeen` off: no row is seen, so every session that needs input counts in the pill. `rule` places each row
/// (Last Call, Older); without it the classifier's groups stay.
public func group(_ rows: [SessionRow], query: String, marks: SessionMarks = SessionMarks(), includeOlder: Bool = false,
                  trackSeen: Bool = true, rule: LastCallRule? = nil, now: Date = Date()) -> GroupedSessions {
    // A result with a subagent at work is not done: the session waits for it (Background).
    let atWork = Dictionary(grouping: rows.filter { $0.isSubAgent && $0.status.state.group == .running }.compactMap(\.parentId)) { $0 }
    let waitingRows = rows.map { r -> SessionRow in
        guard let n = atWork[r.id]?.count, [.ready, .finished].contains(r.status.state) else { return r }
        var r = r
        r.status = SessionStatus(.background, n == 1 ? "1 subagent" : "\(n) subagents", since: r.status.since)
        r.subAgentsAtWork = n
        return r
    }
    let focus = Dictionary(waitingRows.compactMap { row in row.session?.lastFocusedAt.map { (row.id, $0) } }, uniquingKeysWith: max)
    let rows = waitingRows.map { row in
        var r = row
        let ownerSeen = r.bouncerId.flatMap { focus[$0] }.map { $0 >= r.status.since } ?? false
        // A muted Orca chat starts no alert, also when opened sessions keep theirs.
        r.isSeen = r.orcaChat?.isMuted == true || trackSeen && (marks.isSeen(r) || ownerSeen)
        return rule?.place(r, seen: r.isSeen, now: now) ?? r
    }
    let q = query.trimmingCharacters(in: .whitespaces)
    func matches(_ r: SessionRow) -> Bool {
        guard !q.isEmpty else {
            return (includeOlder || r.status.group != .older || marks.isStarred(r)) && !marks.hidden.contains(r.id) && !marks.isDone(r)
        }
        let fields = [r.title, URL(fileURLWithPath: r.cwd).lastPathComponent, r.branch ?? ""] + r.tickets.flatMap { [$0.identifier, $0.title ?? ""] }
        return fields.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
    // Listed: not archived, and without a search also not older, hidden or done.
    func listed(_ r: SessionRow) -> Bool { r.status.group != .hidden && (!q.isEmpty || matches(r)) }
    let byId = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
    let bouncers = Set(rows.compactMap { $0.status.group == .hidden ? nil : $0.bouncerId })
    func root(of r: SessionRow) -> SessionRow? {
        var seen: Set = [r.id], root: SessionRow?
        while !bouncers.contains((root ?? r).id), let id = (root ?? r).parentId,
              let parent = byId[id], seen.insert(id).inserted {
            // An old Bouncer or Orca chat still owns its visible Bartenders or workers. Explicit marks and archives keep their usual effect.
            let agedOwner = ((root ?? r).bouncerId == id || r.orcaChat?.parentId != nil) && parent.status.group == .older
                && !marks.hidden.contains(id) && !marks.isDone(parent)
            guard listed(parent) || agedOwner else { break }
            root = parent
        }
        return root?.bouncerId == nil ? root : nil
    }
    var children: [String: [SessionRow]] = [:]
    var top: [SessionRow] = []
    for r in rows {
        if let parent = root(of: r) { children[parent.id, default: []].append(r) }
        else if r.bouncerId == nil, r.orcaChat?.parentId == nil { top.append(r) }
    }
    var g = GroupedSessions()
    for var r in top {
        // A search shows a matching row with all its children, else the row with its matching children.
        let members = children[r.id] ?? []
        for child in members where child.bouncerId == r.id && !marks.hidden.contains(child.id) && !marks.isDone(child) {
            if child.status.group.rawValue < r.countedGroup.rawValue { r.bartenderGroup = child.status.group }
        }
        let shown = members.filter { $0.status.group != .hidden && (!q.isEmpty && matches(r) || matches($0)) }
        guard matches(r) || !shown.isEmpty else { continue }
        r.children = shown.map { child in
            var c = child.titled(under: r)
            // A grandchild shows under the root: it drops the tickets of its own parent and of the root.
            let above = [r] + (child.parentId.flatMap { byId[$0] }.map { [$0] } ?? [])
            c.tickets.removeAll { t in above.contains { $0.tickets.contains { $0.url == t.url } } }
            c.isIsolated = URL(fileURLWithPath: c.cwd).standardizedFileURL.path != URL(fileURLWithPath: r.cwd).standardizedFileURL.path
            return c
        }
            .sorted { ($0.status.group.rawValue, $1.lastActivityAt) < ($1.status.group.rawValue, $0.lastActivityAt) }
        if marks.hidden.contains(r.id) {
            if r.status.group != .hidden { g.hidden.append(r) }
            continue
        }
        if marks.isStarred(r), r.status.group != .hidden {
            g.starred.append(r)
            continue
        }
        switch r.listGroup {
        case .yourTurn: g.yourTurn.append(r)
        case .running: g.running.append(r)
        case .quiet: g.quiet.append(r)
        case .older: g.older.append(r)
        case .hidden: break
        }
    }
    // The longest wait of the row or a child that needs input.
    func waitingSince(_ r: SessionRow) -> Date {
        r.withChildren.filter { $0.status.group == .yourTurn }.map(\.status.since).min() ?? r.status.since
    }
    g.yourTurn.sort { waitingSince($0) < waitingSince($1) }
    g.starred.sort { ($0.listGroup.rawValue, $1.lastActivityAt) < ($1.listGroup.rawValue, $0.lastActivityAt) }
    for keyPath in [\GroupedSessions.running, \.quiet, \.older, \.hidden] {
        g[keyPath: keyPath].sort { $0.lastActivityAt > $1.lastActivityAt }
    }
    return g
}
