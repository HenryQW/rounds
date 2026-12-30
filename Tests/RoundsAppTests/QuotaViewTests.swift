import AppKit
import SwiftUI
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

/// Draws the page at its first width with one Codex account for each item of `accounts`: its limits and their percent left.
@MainActor private func draw(_ accounts: [[(name: String, left: Double)]]) throws -> NSBitmapImageRep {
    let items = accounts.enumerated().map { i, limits -> [String: Any] in
        ["provider": "codex", "alias": "Account \(i)", "pin": "codex/\(i)", "windows": limits.map { ["name": $0.name, "remaining": $0.left] }]
    }
    let quotas = try JSONSerialization.data(withJSONObject: ["data": items])
    // The page starts a read. It gets no answer, so it changes nothing.
    let store = QuotaStore(keys: .init(read: { "test-key" }, save: { _ in }, delete: {}), defaults: try #require(UserDefaults(suiteName: "rounds-quota-view-test"))) { _ in
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
    }
    store.setDemo(address: try MagpieAddress("https://magpie.example"), reply: try QuotaReply(quotas: quotas, accounts: Data(#"{"data":[]}"#.utf8)), readAt: nil, problem: nil)
    let view = NSHostingView(rootView: QuotaView(store: store, state: QuotaPageState()).frame(width: 730, height: 300))
    view.frame = NSRect(x: 0, y: 0, width: 730, height: 300)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer { window.contentView = nil }
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    return image
}

/// The left edge, in points, of what differs between two drawings.
private func leftEdge(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> CGFloat {
    let (p, q) = (try #require(a.bitmapData), try #require(b.bitmapData)), pixel = a.bitsPerPixel / 8
    let x = (0..<a.pixelsWide).first { x in
        (0..<a.pixelsHigh).contains { y in (0..<pixel).contains { p[y * a.bytesPerRow + x * pixel + $0] != q[y * b.bytesPerRow + x * pixel + $0] } }
    }
    return CGFloat(try #require(x)) * a.size.width / CGFloat(a.pixelsWide)
}

/// Changes one heading, then one value: each time, only that text differs. The columns are 104 pt apart.
@Test(arguments: [["7 days"], ["5 hours", "Balance"], ["Balance"], ["5 hours", "7 days", "Balance"]])
@MainActor func eachValueIsUnderItsHeadingWhenAnAccountLacksALimit(has: [String]) throws {
    func page(_ name: String = "", as heading: String = "", left: Double = 70) throws -> NSBitmapImageRep {
        try draw([["5 hours", "7 days", "Balance"], has].enumerated().map { i, names in
            names.map { ($0 == name && !heading.isEmpty ? heading : $0, i == 1 && $0 == name ? left : 70) }
        })
    }
    let plain = try page()
    for name in has {
        let heading = try leftEdge(plain, page(name, as: "Month")), value = try leftEdge(plain, page(name, left: 20))
        #expect(abs(heading - value) < 4, "\(name): heading at \(heading), value at \(value)")
    }
}
