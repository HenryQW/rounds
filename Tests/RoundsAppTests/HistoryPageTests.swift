import AppKit
import Foundation
import RoundsUI
import SwiftUI
import Testing
@testable import Rounds
@testable import RoundsCore

/// The page in a window off the screen, for the last 7 days with `waits` (nil: the first load runs).
@MainActor private final class HistoryPage {
    let state = HistoryState()
    private let window: PageWindow, host: NSHostingView<AnyView>
    private let keptPeriod = appDefaults.object(forKey: "historyPeriod")

    init(_ waits: [WaitInterval]?, now: Date, width: CGFloat = 730) {
        state.period = .week
        state.summary = waits.map { HistorySummary($0, period: .week, now: now, calendar: .current) }
        window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: width, height: 1100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(SettingsPageForm("History", "", isWide: true) { [state] in HistorySections(model: AppModel(banner: nil), state: state) }))
        window.contentView = host
        Element.turnOn()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        appDefaults.set(keptPeriod, forKey: "historyPeriod")
    }

    var elements: [Element] { Element(object: host).all }
    var words: [String] { elements.flatMap { [$0.label, $0.text] }.filter { !$0.isEmpty } }
    var right: Double { window.frame.maxX }
}

private let now = Date()

private func wait(_ minutes: Double, _ state: SessionState, _ title: String) -> WaitInterval {
    let end = now.addingTimeInterval(-86_400)
    return WaitInterval(start: end.addingTimeInterval(-minutes * 60), end: end, state: state, source: "codex", rowId: title, project: "atlas", title: title)
}

@MainActor @Test func theNumbersSayWhatTheyCountAndTheLegendHasTheTimeOfEachState() throws {
    let page = HistoryPage([wait(70, .needsInput, "Plan"), wait(20, .ready, "Parse"), wait(10, .ready, "Tidy")], now: now)
    defer { page.close() }
    for (label, help) in [("time waited: 1 h 40 min", "Needs input, Failed or Ready."), ("waits: 3", "Times a session waited."), ("median wait: 20 min", "Half the waits were shorter.")] {
        #expect(try #require(page.elements.first { $0.label == label }, "\(label) in \(page.words)").help == help)
    }
    for (state, time) in [("Needs input", "1 h 10 min"), ("Failed", "0 min"), ("Ready", "30 min")] {
        #expect(page.words.contains { $0.hasPrefix(state) && $0.hasSuffix(time) }, "\(state) in \(page.words)")
    }
    // A long wait names its state, so the colour of the dot is not the only sign.
    #expect(page.words.contains { $0.contains("Plan") && $0.contains("Needs input") && $0.contains("atlas · Codex") }, "\(page.words)")
}

@MainActor @Test func aPeriodWithNoWaitsSaysSoOneTimeAndOnlyAfterTheLoad() {
    for (waits, count) in [([WaitInterval]?.some([]), 1), (nil, 0)] {
        let page = HistoryPage(waits, now: now)
        defer { page.close() }
        #expect(page.words.filter { $0 == "No waits in this period." }.count == count, "\(page.words)")
        #expect(!page.words.contains("Longest waits") && page.words.contains("waits: 0"))
    }
}

/// 370 pt is the page in the smallest window, without the sidebar.
@MainActor @Test(arguments: [370.0, 730, 1470]) func eachControlFitsInThePage(width: Double) {
    let page = HistoryPage([wait(6000, .needsInput, "Plan"), wait(6000, .failed, "Parse"), wait(3000, .ready, "Tidy")], now: now, width: width)
    defer { page.close() }
    let choices = page.elements.filter { ["Today", "7 Days", "30 Days", "Minutes Waited", "Slow Hours", "Project", "Agent"].contains($0.label) && $0.role == "AXRadioButton" }
    #expect(choices.count == 7, "\(page.elements.map { "\($0.role) \($0.label)" })")
    // VoiceOver reads the name of each control, in this order.
    #expect(page.elements.filter { $0.role == "AXRadioGroup" }.map(\.label) == ["Period", "Chart", "Time waited by"])
    let ends = page.elements.filter { $0.label.contains("waited: ") || $0.label.contains("wait: ") }
    #expect(ends.count == 2)
    for e in choices + ends { #expect(e.frame.maxX <= page.right - 30 + 1 && e.frame.width > 20, "\(e.label) \(e.frame)") }
}
