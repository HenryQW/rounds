import CoreGraphics
import Foundation

/// The one place in Rounds that knows how long the user has been away. macOS has one idle time, and the mouse move of Keep
/// Awake (spec 5.9) resets it as real input does. So the move is made here, and the last real input from before it is kept.
@MainActor
final class UserInput {
    static let shared: UserInput = UserInput(mac: Demo.isOn ? .demo : .real)

    /// What it reads from and does to the Mac; a test gives its own.
    struct Mac {
        /// Seconds since the last input event of any type, our own move included.
        var idle: @MainActor () -> TimeInterval
        /// Not the system clock, which the user can set back.
        var uptime: @MainActor () -> TimeInterval
        var postMove: @MainActor () -> Void
    }

    private let mac: Mac
    /// The uptime at our last move, and at the last real input before it.
    private var last: (move: TimeInterval, input: TimeInterval)?

    init(mac: Mac) { self.mac = mac }

    /// Seconds since the last real input.
    var idle: TimeInterval {
        let now = mac.uptime(), idle = mac.idle()
        // macOS dates the move a moment after we do, so only an event more than 1 s later is real input.
        guard let last, now - idle <= last.move + 1 else { return idle }
        return now - last.input
    }

    /// Seconds since our last move; nil before the first one.
    var sinceMove: TimeInterval? { last.map { mac.uptime() - $0.move } }

    /// Moves the pointer 1 pt to the right and back.
    func moveMouse() {
        let now = mac.uptime()
        last = (now, now - idle)
        mac.postMove()
    }
}

extension UserInput.Mac {
    static let real: Self = Self(
        // ~0 is any input event (`kCGAnyInputEventType`, which Swift does not import).
        idle: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) },
        uptime: { ProcessInfo.processInfo.systemUptime },
        postMove: {
            guard let pointer = CGEvent(source: nil)?.location else { return }
            for place in [CGPoint(x: pointer.x + 1, y: pointer.y), pointer] {
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
        })

    /// Demo mode reads nothing and does nothing.
    static let demo: Self = Self(idle: { 0 }, uptime: { 0 }, postMove: {})
}
