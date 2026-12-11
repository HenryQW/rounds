import Foundation

/// The status item at the top of the menu bar menu (MNU-1, D42): one line for the state, one for the last pass, and a
/// dot in the colour of the state.
public struct MenuStatus: Equatable, Sendable {
    public let title: String
    public let detail: String
    /// Green started, blue while a pass runs, grey stopped, red when gh, the record or the last pass failed.
    public let tone: RowMark.Tone

    /// The dot before the two lines; VoiceOver reads the state line.
    public var dot: RowMark { RowMark(symbol: "circle.fill", tone: tone, name: title) }

    /// - Parameters:
    ///   - problem: the gh warning (not installed, not signed in, error); it replaces the state line.
    ///   - recordError: the record could not be read.
    public init(isOn: Bool, passRunning: Bool, due: Date, now: Date, problem: String?, recordError: String?,
                last: PassSummary?, calendar: Calendar = .current) {
        let state = Self.state(isOn: isOn, passRunning: passRunning, due: due, now: now)
        title = problem ?? state
        if let recordError {
            detail = "Cannot read the record: \(recordError)"
        } else if let last {
            let today = calendar.isDate(last.started, inSameDayAs: now)
            let time = today ? last.started.formatted(date: .omitted, time: .shortened)
                : last.started.formatted(.dateTime.day().month(.abbreviated))
            detail = "Last pass \(time)" + (last.countsText.isEmpty ? "" : " · \(last.countsText)")
        } else {
            detail = "No passes yet"
        }
        let failed = problem != nil || recordError != nil || last?.error != nil || (last?.counts[.error] ?? 0) > 0
        tone = failed ? .failed : !isOn ? .muted : passRunning ? .running : .ready
    }

    /// The state line, also the menu bar icon's VoiceOver text.
    public static func state(isOn: Bool, passRunning: Bool, due: Date, now: Date) -> String {
        guard isOn else { return "Stopped" }
        if passRunning { return "Running · pass in progress" }
        let minutes = max(0, Int((due.timeIntervalSince(now) / 60).rounded(.up)))
        return minutes == 0 ? "Running · next pass now" : "Running · next pass in \(minutes) min"
    }
}
