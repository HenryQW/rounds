/// Whether the screens are dark, and which incoming sessions already made them dark (spec 5.10).
public struct DarkState: Codable, Equatable, Sendable {
    public private(set) var isDark = false
    /// The ids of the incoming sessions at the last update.
    private var seen: Set<Int> = []

    public init() {}

    /// Call it only while the switch is on. A new session makes the screens dark; the end of one changes nothing.
    public mutating func update(sessions: Set<Int>) {
        if !sessions.isSubset(of: seen) { isDark = true }
        seen = sessions
    }

    public mutating func set(dark: Bool) { isDark = dark }
}
