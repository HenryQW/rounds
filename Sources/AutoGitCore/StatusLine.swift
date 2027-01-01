import Foundation

/// The state of House Rules, in the words and the colour of every place that shows it (ATT-3, WIN-2, D53): the
/// foot of the session window, and the head of the sidebar of the Rounds window.
public struct StatusLine: Equatable, Sendable {
    /// The state word: "Running" or "Stopped", or the gh warning in its place.
    public let state: String
    /// When the next pass runs ("Next pass in 4 min", "Pass in progress"). Nil while stopped, and with a gh warning.
    public let next: String?
    /// The last pass: its time (the day for a pass before today) and what it did ("3:46 AM · 2 approved, 1 merged").
    public let last: String
    /// The detail of the one-line form (the foot of the session window), the longest first; the line shows the first
    /// that fits, or none. The pass in progress, else the last pass, then the last pass without its time: a pass of
    /// today keeps what it did, and an older pass keeps its day. A gh warning has no detail, because the warning is
    /// what the user acts on.
    public let briefs: [String]
    /// Green started, blue while a pass runs, grey stopped, orange when the user must install gh or sign in, red when gh,
    /// the record or the last pass failed.
    public let tone: RowMark.Tone

    /// - Parameters:
    ///   - problem: the gh warning (not installed, not signed in, error); it replaces the state.
    ///   - needsUser: the gh warning goes when the user installs gh or signs in.
    ///   - recordError: the record could not be read.
    public init(isOn: Bool, passRunning: Bool, due: Date, now: Date, problem: String?, needsUser: Bool = false, recordError: String?,
                last: PassSummary?, calendar: Calendar = .current) {
        state = problem ?? (isOn ? "Running" : "Stopped")
        next = problem == nil && isOn ? Self.next(passRunning: passRunning, due: due, now: now) : nil
        var briefs: [String]
        if let recordError {
            self.last = "Cannot read the record: \(recordError)"
            briefs = ["Cannot read the record"]
        } else if let last {
            let today = calendar.isDate(last.started, inSameDayAs: now)
            let time = today ? last.started.formatted(date: .omitted, time: .shortened)
                : last.started.formatted(.dateTime.day().month(.abbreviated))
            let counts = last.shortCountsText
            self.last = time + (counts.isEmpty ? "" : " · \(counts)")
            briefs = counts.isEmpty ? [time] : [self.last, today ? counts : "Last pass \(time)"]
        } else {
            self.last = "No passes yet"
            briefs = [self.last]
        }
        if let next, passRunning { briefs = [next] }
        self.briefs = problem == nil ? briefs : []
        let failed = problem != nil || recordError != nil || last?.error != nil || (last?.counts[.error] ?? 0) > 0
        tone = needsUser ? .needsUser : failed ? .failed : !isOn ? .muted : passRunning ? .running : .ready
    }

    /// When the next pass of a started scheduler runs.
    static func next(passRunning: Bool, due: Date, now: Date) -> String {
        if passRunning { return "Pass in progress" }
        let minutes = max(0, Int((due.timeIntervalSince(now) / 60).rounded(.up)))
        return minutes == 0 ? "Next pass now" : "Next pass in \(minutes) min"
    }
}
