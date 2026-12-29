import Foundation

/// The app's one connection to the record. `write` reports a failure itself and returns nil.
@MainActor public protocol RecordStore: AnyObject {
    @discardableResult func write<T>(_ body: (ActionStore) throws -> T) -> T?
}

/// Sends the pending event notices, one at a time, oldest first (EVT-7).
@MainActor public final class EventSweep {
    /// The calls out of the sweep. `settings`, `isOn` and `isStarted` are read again before each send.
    public struct Calls {
        public var isOn: () -> Bool
        /// False after Stop: a review stands for an approval, so it waits. The other notices tell what happened, and go.
        public var isStarted: () -> Bool
        public var settings: () -> ConfigFields
        /// The state of Orca, for its program.
        public var orca: (String) async -> Orca.State
        /// The merge commit of a merged notice that has none.
        public var mergeCommit: (EventPayload) async -> String?
        /// Runs the command; nil, or the error. On the main actor, so no Stop runs between the last check and the start.
        public var send: @MainActor (EventPayload, [String]) async -> String?
        public var log: (Date, String) -> Void

        public init(isOn: @escaping () -> Bool, isStarted: @escaping () -> Bool, settings: @escaping () -> ConfigFields,
                    orca: @escaping (String) async -> Orca.State,
                    mergeCommit: @escaping (EventPayload) async -> String?, send: @escaping @MainActor (EventPayload, [String]) async -> String?,
                    log: @escaping (Date, String) -> Void) {
            (self.isOn, self.isStarted, self.settings, self.orca) = (isOn, isStarted, settings, orca)
            (self.mergeCommit, self.send, self.log) = (mergeCommit, send, log)
        }
    }

    private let store: any RecordStore
    private let calls: Calls
    private var running = false
    private var again = false
    /// The `EventNotice.id` of the send in progress, so a pass does not delete its row.
    public private(set) var sending: String?
    /// The last log line about reviews that wait, so the same line is not logged at each sweep.
    private var waitingLine: String?

    public init(store: any RecordStore, calls: Calls) {
        self.store = store
        self.calls = calls
    }

    /// One sweep; a call while it runs makes it sweep once more.
    public func run() async {
        if running { again = true; return }
        running = true
        repeat {
            again = false
            await sweep()
        } while again
        running = false
    }

    /// With Orca's program as the command and Orca not running, every notice waits and uses no try.
    private func sweep() async {
        guard calls.isOn() else { return }
        let command = calls.settings().events.command
        guard !command.isEmpty else { return logWaitingReviews("the event command is empty") }
        if Orca.isOrca(command) {
            let orca = await calls.orca(command[0])
            guard orca == .running else { return logWaitingReviews(orca == .notInstalled ? "Orca is not found" : "Orca is not running") }
        }
        waitingLine = nil
        for e in store.write({ try $0.pendingEvents() }) ?? [] {
            var p = e.payload
            // The recipient at send time: a new bot, or a route turned off, applies to the notices not sent yet.
            guard recipient(of: p, calls.settings()) != nil else { continue }
            if p.kind == .merged, p.mergeCommitSHA == nil { p.mergeCommitSHA = await calls.mergeCommit(p) }
            // The awaits above let a pass, a merge, the switch or the settings change what is to send.
            let config = calls.settings()
            guard calls.isOn(), !config.events.command.isEmpty else { return }
            guard let recipient = recipient(of: p, config) else { continue }
            p.recipient = recipient
            guard store.write({ try $0.pendingEvents() })?.contains(e) == true else { continue }
            let at = Date()
            sending = e.id
            let error = await calls.send(p, config.events.command)
            sending = nil
            if let error {
                let tries = store.write { try $0.eventFailed(e, payload: p, error: error, at: at) } ?? 0
                calls.log(at, "error event \(p.kind.rawValue) \(p.url): \(error)"
                    + (tries >= Events.maxTries ? "; no more tries after \(Events.maxTries)" : ""))
            } else {
                store.write { try $0.eventSent(e, payload: p, at: at) }
                calls.log(at, "event \(p.kind.rawValue) \(p.url) to \(p.recipient)")
            }
        }
    }

    private func recipient(of p: EventPayload, _ config: ConfigFields) -> String? {
        p.kind == .review && !calls.isStarted() ? nil : config.recipient(of: p)
    }

    /// Reviews stand for approvals, so a sweep that cannot send them says so in the log.
    private func logWaitingReviews(_ why: String) {
        let config = calls.settings()
        guard !config.approve.reviewer.isEmpty, let pending = store.write({ try $0.pendingEvents() }) else { return }
        let count = pending.count { $0.payload.kind == .review && recipient(of: $0.payload, config) != nil }
        let line = count == 0 ? nil : "\(count) review \(count == 1 ? "notice waits" : "notices wait"): \(why)"
        if let line, line != waitingLine { calls.log(Date(), line) }
        waitingLine = line
    }
}

extension Pass {
    /// A live pass after its fetch: plans it from the record, performs it, and queues a notice for each review. `record`
    /// adds the row of an action. `off`: why no action can start now (GEN-2, JOB-8), or nil. `sending`: `EventSweep.sending`.
    /// Returns the error that stopped the pass, or nil.
    @MainActor public static func run(_ snap: GitHubData.Snapshot, config c: ConfigFields, store: any RecordStore,
                                      settings: () -> (ConfigFields, String?), off: () -> String?, sending: () -> String?,
                                      write: @MainActor ([String]) async -> String?, record: (Action, String?) async -> Bool) async -> String? {
        guard let plan = store.write({ try $0.plan(snap, config: c) }) else { return "Cannot read the record" }
        let stopped = await perform(plan, config: c, settings: settings, off: off, write: write) { action, error in
            if case .review(let pr, let reviewer, let reasons, let requestedAt) = action {
                // Before the action row: a crash between the two loses a row and never asks twice.
                let notice = Events.review(pr, reviewer: reviewer, reasons: reasons, requestedAt: requestedAt, config: c, at: Date())
                guard store.write({ try $0.apply(notice, at: Date()) }) != nil else { return false }
            }
            return await record(action, error)
        }
        // After a change of Auto Review the next pass asks again, with the new rules.
        let wanted = settings().0.approve == c.approve ? Events.reviewIDs(Pass.plan(snap, config: c)) : []
        store.write { try $0.keepReviews(wanted, sending: sending()) }
        return stopped
    }
}
