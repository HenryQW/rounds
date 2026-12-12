import Foundation
import RoundsUI
import Testing

@Test func rowAgeIsTheSameTextForASessionAndAPullRequest() {
    let now = Date(timeIntervalSince1970: 1796637600), english = Locale(identifier: "en_GB")
    func age(_ seconds: TimeInterval) -> String { RowAge.text(now.addingTimeInterval(-seconds), now: now, locale: english) }
    #expect([25 * 60, 6 * 3600, 86_400].map(age) == ["25 min ago", "6 hr ago", "1 day ago"])
    // A time that is ahead of this clock is 1 second old, never "in 0 sec".
    #expect([0, -5].map(age) == ["1 sec ago", "1 sec ago"])
}
