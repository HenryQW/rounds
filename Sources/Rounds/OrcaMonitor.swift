import AppKit
import AutoGitCore
import RoundsCore

/// The chats of the user with Orca bots, from the `orca` command (spec 2.5.1). Each call runs off the main thread, at
/// most 3 Items calls at once; the state stays on the main actor. Polls run only while Orca runs.
@MainActor
final class OrcaMonitor {
    enum Status: Equatable {
        case notFound, notRunning
        /// Before the first reply.
        case checking
        /// The chats did not load.
        case noAnswer
        /// Only the Items or the bot list did not load; the chat rows go on.
        case noItems
        /// The number of chats, without the workers under them.
        case connected(Int)
    }

    typealias Run = @Sendable ([String]) async throws -> CommandResult
    nonisolated static let bundleId = "com.stablyai.orca"

    private let run: Run
    private let isInstalled: () -> Bool
    private let isRunning: () -> Bool
    private let now: () -> Date
    private let onUpdate: ([OrcaChat], Status) -> Void
    private var homes = OrcaPoll<OrcaHomes>(every: 5)
    private var bots = OrcaPoll<[String]>(every: 300)
    private var items: [String: OrcaPoll<[OrcaItem]>] = [:]
    private var times = OrcaAskTimes()
    private var mutes = OrcaMutes()
    /// The arguments of the calls that run now: a call never overlaps itself.
    private var calls: Set<[String]> = []
    /// Moves when the monitor stops or Orca quits; a reply from before is dropped.
    private var generation = 0
    private var timer: Timer?
    private var observer: (any NSObjectProtocol)?
    private var lastReport: ([OrcaChat], Status)?

    init(run: @escaping Run = OrcaMonitor.command(),
         isInstalled: @escaping () -> Bool = { FileManager.default.isExecutableFile(atPath: Orca.program) },
         isRunning: @escaping () -> Bool = { NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains { !$0.isTerminated } },
         now: @escaping () -> Date = Date.init,
         onUpdate: @escaping ([OrcaChat], Status) -> Void) {
        (self.run, self.isInstalled, self.isRunning, self.now, self.onUpdate) = (run, isInstalled, isRunning, now, onUpdate)
    }

    nonisolated static func command(_ program: String = Orca.program) -> Run {
        { try await Shell.run(program, $0, env: Events.environment(nil), timeout: .seconds(5)) }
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
        homes.makeDue()
        bots.makeDue()
        for bot in items.keys { items[bot]?.makeDue() }
        tick()
    }

    /// Opens the chat in Orca (a worker outside a bot home: its workspace); true only when Orca confirms it.
    /// Call `show` to bring Orca to the front.
    func open(_ chat: OrcaChat) async -> Bool {
        if let id = chat.worktreeId {
            return await answer(["worktree", "activate", "--worktree", "id:" + id, "--json"]) { reply in
                guard orcaActivated(reply, worktreeId: id) else { throw OrcaReplyError.notOK }
                return true
            } ?? false
        }
        return await answer(["bot", "chats", "open", chat.id, "--bot=" + chat.bot, "--focus", "--json"]) { reply in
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
        (homes, bots, items) = (OrcaPoll(every: 5), OrcaPoll(every: 300), [:])
    }

    /// Every 5 s and after each reply: drops old values, starts the calls that are due and joins again (a snooze can end).
    private func tick() {
        guard timer != nil else { return }
        let time = now()
        if isInstalled(), isRunning() {
            dropOldValues(time)
            poll(\.homes, ["worktree", "ps", "--environment", "local", "--limit", "1000", "--json"], parse: { try OrcaHomes(json: $0) })
            poll(\.bots, ["bot", "list", "--json"], parse: parseOrcaBots) { names in
                self.items = Dictionary(names.map { ($0, self[itemsOf: $0]) }) { first, _ in first }
            }
            // The longest due first, so many slow bots do not keep one from its turn.
            for bot in items.sorted(by: { ($0.value.due, $0.key) < ($1.value.due, $1.key) }).map(\.key) where calls.count(where: { $0[1] == "item" }) < 3 {
                poll(\.[itemsOf: bot], ["bot", "item", "list", "--bot=" + bot, "--status", "needs_you", "--limit", "100", "--json"],
                     parse: parseOrcaItems) { self.times.update(bot: bot, $0, now: self.now()) }
            }
        } else {
            reset()
        }
        publish(time)
    }

    /// Its own report, before a new reply comes in, so only the rows that fall back are muted.
    private func dropOldValues(_ now: Date) {
        if homes.expire(at: now) { publish(now, dropped: \OrcaMonitor.homes) }
        for bot in items.keys where items[bot]?.expire(at: now) == true { publish(now, dropped: \OrcaMonitor.[itemsOf: bot]) }
    }

    private subscript(itemsOf bot: String) -> OrcaPoll<[OrcaItem]> {
        get { items[bot] ?? OrcaPoll(every: 15) }
        // A reply for a bot that left the list is dropped.
        set { items[bot]? = newValue }
    }

    private func poll<Value: Sendable>(_ path: ReferenceWritableKeyPath<OrcaMonitor, OrcaPoll<Value>>, _ arguments: [String],
                                       parse: @escaping @Sendable (Data) throws -> Value, then: @escaping (Value) -> Void = { _ in }) {
        guard self[keyPath: path].isDue(now()), calls.insert(arguments).inserted else { return }
        self[keyPath: path].started(at: now())
        let started = generation
        Task {
            let value = await answer(arguments, parse: parse)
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

    /// The parsed reply, or nil when the call failed. The log has the command and the exit status, never a reply.
    private func answer<Value: Sendable>(_ arguments: [String], parse: @escaping @Sendable (Data) throws -> Value) async -> Value? {
        let run = run
        return await Task.detached(priority: .utility) {
            var status: Int32?
            do {
                let result = try await run(arguments)
                status = result.status
                if result.status == 0 { return try parse(Data(result.out.utf8)) }
            } catch {
                // Not logged: a parse error can hold text of the reply.
            }
            log.error("orca \(arguments[0], privacy: .public) \(arguments[1], privacy: .public) failed: exit \(status ?? -1)")
            return nil
        }.value
    }

    private func publish(_ now: Date, dropped: AnyKeyPath? = nil) {
        let chats = mutes.apply(to: joinOrca(homes.value, items: items.compactMapValues(\.value), times: times, now: now),
                                before: lastReport?.0 ?? [], dropped: dropped)
        let status: Status = if !isInstalled() { .notFound } else if !isRunning() { .notRunning }
            else if homes.failures > 0 { .noAnswer }
            else if bots.failures > 0 || items.values.contains(where: { $0.failures > 0 }) { .noItems }
            else if homes.value == nil { .checking }
            else { .connected(chats.count { $0.parentId == nil }) }
        guard lastReport.map({ $0 != (chats, status) }) ?? true else { return }
        lastReport = (chats, status)
        onUpdate(chats, status)
    }
}
