import Foundation
import Testing
@testable import Rounds
@testable import RoundsCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func words(_ window: [String: Any]) throws -> QuotaWords {
    QuotaWords(try #require(QuotaLimit(window: window.merging(["name": "5 hours"]) { a, _ in a })), now: now)
}

@Test(arguments: [(100, "100% left"), (19.9, "19% left"), (1, "1% left"), (0.4, "<1% left"), (0, "Empty")])
func thePercentNeverSaysMoreThanThereIs(left: Double, text: String) throws {
    #expect(try words(["remaining": left]).value == text)
}

@Test func anUnreadLimitGivesNoPercent() throws {
    let past = now.addingTimeInterval(-60).formatted(.iso8601)
    for window in [["remaining": 100.0, "notReadSince": past], ["remaining": 100.0, "resetsAt": past]] as [[String: Any]] {
        let words = try words(window)
        #expect(words.value == "Not read" && words.line == "since the reset")
    }
}

@Test func anEmptyLimitComesBackAndAnotherResets() throws {
    let soon = now.addingTimeInterval(3600).formatted(.iso8601)
    #expect(try words(["remaining": 0.0, "resetsAt": soon]).line?.hasPrefix("back at ") == true)
    #expect(try words(["remaining": 5.0, "resetsAt": soon]).line?.hasPrefix("resets at ") == true)
    #expect(try words(["remaining": 5.0]).line == nil)
}

/// The page is the window without the sidebar (230 pt), and without a scroll bar that always shows (17 pt).
@Test func theLimitsAreInColumnsOnlyWhenTheyFit() {
    #expect(QuotaLayout.hasColumns(4, width: 960 - 230 - 17))
    #expect(!QuotaLayout.hasColumns(5, width: 960 - 230))
    #expect(!QuotaLayout.hasColumns(4, width: 960 - 230, scale: 1.3))
    #expect(!QuotaLayout.hasColumns(1, width: 600 - 230))
}
