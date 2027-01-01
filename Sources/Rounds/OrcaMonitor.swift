import AppKit
import AutoGitCore
import RoundsCore

/// The chats of the user with Orca bots, from the `orca` command (spec 2.5.1): on this Mac, and on each paired server
/// that has bots. Each call runs off the main thread, at most 3 Items calls at once for each Mac; the state stays on
/// the main actor. Polls run only while Orca runs.
@MainActor
final class OrcaMonitor {
    /// Of this Mac alone, but for the count of the chats.
    enum Status: Equatable {
        case notFound, notRunning
        /// Before the first reply.
        case checking
        /// The chats did not load.
        case noAnswer
        /// Only the Items or the bot list did not load; the chat rows go on.
        case noItems
        /// The number of chats on all Macs, without the workers under them.
        case connected(Int)
    }

    /// The chats, the state of this Mac, and a line for each other Mac that gives no chats or Items now.
    typealias Report = (chats: [OrcaChat], status: Status, away: [String])

    /// The bots of one Mac.
    private struct Host {
        var homes = OrcaPoll<OrcaHomes>(every: 5)
        var items: [String: OrcaPoll<[OrcaItem]>] = [:]
        /// When the chats of another Mac came in. Until the Items of each bot are in too, or for 60 s, only its chats with
        /// a prompt show: any other chat can have a question, and would show as finished or failed.
        var chatsSince: Date?
        var isLoaded = false

        /// Keeps the polls of the bots that stay.
        mutating func follow(_ bots: some Sequence<String>) {
            items = Dictionary(bots.map { ($0, items[$0] ?? OrcaPoll(every: 15)) }) { first, _ in first }
        }
    }

    typealias Run = @Sendable ([String]) async throws -> CommandResult
    nonisolated static let bundleId = "com.stablyai.orca"

    private let run: Run
    private let isInstalled: () -> Bool
    private let isRunning: () -> Bool
    private let now: () -> Date
    private let onUpdate: (Report) -> Void
    private var bots = OrcaPoll<OrcaBots>(every: 300)
    /// This Mac (nil) is always in it.
    private var hosts: [OrcaServer?: Host] = [.none: Host()]
    private var times: [OrcaServer?: OrcaAskTimes] = [:]
    private var mutes = OrcaMutes()
    /// The arguments of the calls that run now: a call never overlaps itself.
    private var calls: Set<[String]> = []
    /// Moves when the monitor stops or Orca quits; a reply from before is dropped.
    private var generation = 0
    private var timer: Timer?
    private var observer: (any NSObjectProtocol)?
    private var lastReport: Report?

    init(run: @escaping Run = OrcaMonitor.command(),
         isInstalled: @escaping () -> Bool = { FileManager.default.isExecutableFile(atPath: Orca.program) },
         isRunning: @escaping () -> Bool = { NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains { !$0.isTerminated } },
         now: @escaping () -> Date = Date.init,
         onUpdate: @escaping (Report) -> Void) {
        (self.run, self.isInstalled, self.isRunning, self.now, self.onUpdate) = (run, isInstalled, isRunning, now, onUpdate)
    }

    nonisolated static func command(_ program: String = Orca.program) -> Run {
        // Orca waits 4 s for a server that is away before it lists the bots.
        { try await Shell.run(program, $0, env: Events.environment(nil), timeout: .seconds($0.starts(with: ["bot", "list"]) ? 10 : 5)) }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        // Also while an alert is open.
        timer.map { RunLoop.main.add($0, forMode: .common) }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleId else { return }
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observer.map(NSWorkspace.shared.notificationCenter.removeObserver)
        observer = nil
        reset()
        lastReport = nil
    }

    /// Runs every call now: the session window opened.
    func refresh() {
        bots.makeDue()
        for (server, host) in hosts {
            self[homesOf: server].makeDue()
            for bot in host.items.keys { self[itemsOf: bot, server].makeDue() }
        }
        tick()
    }

    /// Opens the chat in Orca on the Mac of its bot (a worker outside a bot home: its workspace); true only when that
    /// Orca confirms it. Call `show` to bring Orca of this Mac to the front.
    func open(_ chat: OrcaChat) async -> Bool {
        let server = chat.server.map { [$0.argument] } ?? []
        if let id = chat.worktreeId {
            return await answer(["worktree", "activate", "--worktree", "id:" + id, "--json"] + server) { reply in
                guard orcaActivated(reply, worktreeId: id) else { throw OrcaReplyError.notOK }
                return true
            } ?? false
        }
        return await answer(["bot", "chats", "open", chat.id, "--bot=" + chat.bot, "--focus", "--json"] + server) { reply in
            guard orcaOpened(reply, chatId: chat.id) else { throw OrcaReplyError.notOK }
            return true
        } ?? false
    }

    /// Brings Orca to the front, also when it is hidden.
    func show() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: Orca.app), configuration: NSWorkspace.OpenConfiguration())
    }

    /// The question times stay, so the same question does not ring again when Orca comes back.
    private func reset() {
        generation += 1
        (bots, hosts) = (OrcaPoll(every: 300), [.none: Host()])
    }

    /// Every 5 s and after each reply: drops old values, starts the calls that are due and joins again (a snooze can end).
    private func tick() {
        guard timer != nil else { return }
        let time = now()
        if isInstalled(), isRunning() {
            dropOldValues(time)
            poll(\.bots, ["bot", "list", "--json"], parse: { try OrcaBots(json: $0) }, then: follow)
            for server in hosts.keys { poll(server) }
        } else {
            reset()
        }
        publish(time)
    }

    private func poll(_ server: OrcaServer?) {
        let environment = server.map { [$0.argument] } ?? []
        poll(\.[homesOf: server], ["worktree", "ps"] + (server == nil ? ["--environment", "local"] : environment) + ["--limit", "1000", "--json"],
             server: server, parse: { try OrcaHomes(json: $0) }) { homes in
            // The bot list waits for each server that is away, and the Items of this Mac do not wait for that.
            if server == nil, self.bots.value == nil { self.hosts[server]?.follow(homes.folders.keys) }
        }
        // One call asks whether the other Mac is back.
        guard let host = hosts[server], server == nil || (host.homes.value != nil && host.homes.failures == 0) else { return }
        func running() -> Int { calls.count { $0[1] == "item" && $0.last == (server?.argument ?? "--json") } }
        // The longest due first, so many slow bots do not keep one from its turn.
        for bot in host.items.sorted(by: { ($0.value.due, $0.key) < ($1.value.due, $1.key) }).map(\.key) where running() < 3 {
            poll(\.[itemsOf: bot, server], ["bot", "item", "list", "--bot=" + bot, "--status", "needs_you", "--limit", "100", "--json"] + environment,
                 server: server, parse: parseOrcaItems) { self.times[server, default: OrcaAskTimes()].update(bot: bot, $0, now: self.now()) }
        }
    }

    /// The bots of a server that is away are not in the list, so that server keeps the bots it had.
    private func follow(_ list: OrcaBots) {
        hosts = hosts.filter { server, _ in list.names[server] != nil || server.map { list.unreachable.contains($0.name) } ?? true }
        for (server, names) in list.names { hosts[server, default: Host()].follow(names) }
    }

    /// Its own report, before a new reply comes in, so only the rows that fall back are muted.
    private func dropOldValues(_ now: Date) {
        for (server, host) in hosts {
            if self[homesOf: server].expire(at: now) {
                // All of another Mac goes at once: a chat that only loses its Item looks answered.
                if server != nil {
                    hosts[server] = Host(homes: self[homesOf: server])
                    hosts[server]?.follow(host.items.keys)
                }
                publish(now, dropped: \OrcaMonitor.[homesOf: server], of: server)
            }
            guard server == nil || host.homes.failures == 0 else { continue }
            for bot in host.items.keys where self[itemsOf: bot, server].expire(at: now) { publish(now, dropped: \OrcaMonitor.[itemsOf: bot, server], of: server) }
        }
    }

    // A reply for a server or a bot that left the list is dropped.
    private subscript(homesOf server: OrcaServer?) -> OrcaPoll<OrcaHomes> {
        get { hosts[server]?.homes ?? OrcaPoll(every: 5) }
        set { hosts[server]?.homes = newValue }
    }

    private subscript(itemsOf bot: String, server: OrcaServer?) -> OrcaPoll<[OrcaItem]> {
        get { hosts[server]?.items[bot] ?? OrcaPoll(every: 15) }
        set { hosts[server]?.items[bot]? = newValue }
    }

    private func poll<Value: Sendable>(_ path: ReferenceWritableKeyPath<OrcaMonitor, OrcaPoll<Value>>, _ arguments: [String], server: OrcaServer? = nil,
                                       parse: @escaping @Sendable (Data) throws -> Value, then: @escaping (Value) -> Void = { _ in }) {
        guard self[keyPath: path].isDue(now()), calls.insert(arguments).inserted else { return }
        self[keyPath: path].started(at: now())
        let started = generation
        Task {
            // Another Mac can be away for days, so the log has only when that begins and ends.
            let isAway = server != nil && self[keyPath: path].failures > 0
            let value = await answer(arguments, logsFailure: !isAway, parse: parse)
            if isAway, value != nil { log.notice("\(orcaCall(arguments, "answers again"), privacy: .public)") }
            calls.remove(arguments)
            if generation == started {
                dropOldValues(now())
                if let value {
                    self[keyPath: path].succeeded(value, at: now())
                    mutes.recovered(path)
                    then(value)
                } else {
                    self[keyPath: path].failed(at: now())
                }
            }
            tick()
        }
    }

    /// The parsed reply, or nil when the call failed. The log has the line of `orcaFailure`, never a reply.
    private func answer<Value: Sendable>(_ arguments: [String], logsFailure: Bool = true, parse: @escaping @Sendable (Data) throws -> Value) async -> Value? {
        let run = run
        return await Task.detached(priority: .utility) {
            var status: Int32?, reply = Data()
            do {
                let result = try await run(arguments)
                (status, reply) = (result.status, Data(result.out.utf8))
                if result.status == 0 { return try parse(reply) }
            } catch {
                // Not logged: a parse error can hold text of the reply.
            }
            if logsFailure { log.error("\(orcaFailure(arguments, exit: status, reply: reply), privacy: .public)") }
            return nil
        }.value
    }

    private func publish(_ now: Date, dropped: AnyKeyPath? = nil, of droppedServer: OrcaServer? = nil) {
        let rows = hosts.flatMap { server, host in
            // An Items reply can land after the rows of its Mac are dropped.
            if server != nil, host.homes.value == nil { return [OrcaChat]() }
            let rows = joinOrca(host.homes.value, items: host.items.compactMapValues(\.value), times: times[server] ?? OrcaAskTimes(), now: now, server: server)
            guard server != nil, !host.isLoaded else { return rows }
            let since = host.chatsSince ?? now, unknown = host.items.filter { $0.value.value == nil }
            hosts[server]?.chatsSince = since
            guard unknown.isEmpty || now.timeIntervalSince(since) >= 60 else { return rows.filter { $0.signals.prompts && $0.parentId == nil } }
            hosts[server]?.isLoaded = true
            // The failed turn can be old, under a question that is not known.
            for chat in rows where chat.status.state == .failed && unknown[chat.bot] != nil {
                mutes.mute(chat, until: \OrcaMonitor.[itemsOf: chat.bot, server])
            }
            return rows
        }
        let chats = mutes.apply(to: rows.sorted { $0.rowId < $1.rowId }, before: lastReport?.chats ?? [], dropped: dropped, of: droppedServer)
        let local = hosts[.none] ?? Host()
        let status: Status = if !isInstalled() { .notFound } else if !isRunning() { .notRunning }
            else if local.homes.failures > 0 { .noAnswer }
            else if bots.failures > 0 || local.items.values.contains(where: { $0.failures > 0 }) { .noItems }
            else if local.homes.value == nil { .checking }
            else { .connected(chats.count { $0.parentId == nil }) }
        let report = (chats, status, awayLines())
        guard lastReport.map({ $0 != report }) ?? true else { return }
        lastReport = report
        onUpdate(report)
    }

    /// The state of each other Mac that does not give all, for Settings > Sources.
    private func awayLines() -> [String] {
        let servers = hosts.compactMap { server, host in server.map { ($0.name, host) } }
        // The own calls of a server that Rounds knows are newer than the bot list.
        let unknown = (bots.value?.unreachable ?? []).subtracting(servers.map(\.0))
        let away = servers.filter { $0.1.homes.failures > 0 }.map(\.0) + unknown
        let noItems = servers.filter { $0.1.homes.failures == 0 && $0.1.items.values.contains { $0.failures > 0 } }.map(\.0)
        return away.sorted().map { $0 + " cannot be reached." } + noItems.sorted().map { "The Items on \($0) did not load." }
    }
}
