import Foundation

/// Why the Mac stays awake now, if it does (spec 5.9): the session that the user started, else the selected apps that run.
public struct AwakeSession: Equatable, Sendable {
    public enum Hold: Equatable, Sendable {
        case indefinite, until(Date)
        /// Bundle ids.
        case apps(Set<String>)
    }

    /// What the user started.
    private var user: Hold?
    /// The selected apps that run now.
    private var running: Set<String> = []
    /// The user pressed Stop while a selected app ran.
    private var stopped = false

    public init() {}

    public var hold: Hold? { user ?? (running.isEmpty || stopped ? nil : .apps(running)) }

    /// `nil`: until the user stops it.
    public mutating func start(until end: Date?) {
        user = end.map(Hold.until) ?? .indefinite
        stopped = false
    }

    public mutating func stop() {
        user = nil
        stopped = !running.isEmpty
    }

    /// The end of the time and an app that quits can come in one call.
    public mutating func update(now: Date, running: Set<String>) {
        if case .until(let end) = user, end <= now { user = nil }
        self.running = running
        if running.isEmpty { stopped = false }
    }

    /// Started minutes until the end, only for a timed session.
    public func minutesLeft(now: Date) -> Int? {
        guard case .until(let end) = hold else { return nil }
        return Int((end.timeIntervalSince(now) / 60).rounded(.up))
    }
}

/// The small mouse move while the Mac is awake and nobody uses it (spec 5.9).
public enum MouseMove {
    /// "ROUNDS", in `CGEventField.eventSourceUserData` of each simulated event. A feature that takes input as the sign
    /// of a person at the Mac must ignore events with this mark, and must not use the idle counters of the system,
    /// which the move resets.
    public static let mark: Int64 = 0x524F_554E_4453

    /// The time until the next move; 0 is now. Real input resets `idle`, so a move comes only `interval` after the last
    /// input. Our own move resets it too, which starts the next interval. `sinceMove` stops a loop when macOS drops the event.
    public static func wait(idle: TimeInterval, sinceMove: TimeInterval?, interval: TimeInterval) -> TimeInterval {
        max(0, interval - min(idle, max(0, sinceMove ?? .infinity)))
    }
}
