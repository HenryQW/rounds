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
        host = NSHostingView(rootView: AnyView(SettingsPageForm("History", "") { [state] in HistorySections(model: AppModel(banner: nil), state: state) }))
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

@MainActor @Test func theListsGiveATimeAsTheNumbersDo() {
    let page = HistoryPage([wait(3025, .needsInput, "Plan")], now: now)
    defer { page.close() }
    // The number at the top, the legend, the longest wait and the project.
    #expect(page.words.filter { $0.contains("50 h 25 min") }.count >= 4, "\(page.words)")
    #expect(!page.words.contains { $0.contains("3025") }, "\(page.words)")
}

@MainActor @Test func theCountOfWaitsHasTheSeparatorOfThousands() {
    let page = HistoryPage(Array(repeating: wait(1, .ready, "Tidy"), count: 1234), now: now)
    defer { page.close() }
    #expect(page.words.contains("waits: \(1234.formatted())"), "\(page.words)")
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
@MainActor @Test(arguments: [370.0, 730, 1470]) func eachControlAndNumberFitsInThePage(width: Double) throws {
    let minutes = Array(repeating: 30.0, count: 55) + [70, 70] + Array(repeating: 95.0, count: 55)
    let waits = minutes.map { wait($0, .needsInput, "Plan") }
    let page = HistoryPage(waits, now: now, width: width), wide = HistoryPage(waits, now: now, width: 1470)
    defer {
        wide.close()
        page.close()
    }
    let choices = page.elements.filter { ["Today", "7 Days", "30 Days", "Minutes Waited", "Slow Hours", "Project", "Agent"].contains($0.label) && $0.role == "AXRadioButton" }
    #expect(choices.count == 7, "\(page.elements.map { "\($0.role) \($0.label)" })")
    // VoiceOver reads the name of each control, in this order.
    #expect(page.elements.filter { $0.role == "AXRadioGroup" }.map(\.label) == ["Period", "Chart", "Time waited by"])
    for e in choices { #expect(e.frame.maxX <= page.right - 30 + 1 && e.frame.width > 20, "\(e.label) \(e.frame)") }
    for label in ["time waited: 116 h 55 min", "waits: 112", "median wait: 1 h 10 min"] {
        let number = try #require(page.elements.first { $0.label == label }, "\(label) in \(page.words)").frame
        let whole = try #require(wide.elements.first { $0.label == label }).frame
        // A cut number is narrower than in a wide window.
        #expect(number.maxX <= page.right - 30 + 1 && abs(number.width - whole.width) < 1, "\(label) \(number) \(whole)")
    }
}

/// Each part of a line of pixels that `isMark` takes, in points. Two parts with less than `gap` between them are one.
private func parts(_ columns: Int, scale: Double, gap: Double, _ isMark: (Int) -> Bool) -> [ClosedRange<Double>] {
    (0..<columns).filter(isMark).reduce(into: []) { found, x in
        let left = Double(x) / scale, right = Double(x + 1) / scale
        if let last = found.last, left - last.upperBound < gap { found[found.count - 1] = last.lowerBound...right } else { found.append(left...right) }
    }
}

/// Each label of Today is whole and under a bar, and the first bar has one, in each hour of the day. 306 pt: the chart in the narrowest window.
@MainActor @Test(arguments: [306.0, 900]) func eachHourLabelIsUnderItsBar(width: Double) throws {
    let state = HistoryState(), midnight = Calendar.current.startOfDay(for: now), kept = appDefaults.object(forKey: "historyPeriod")
    state.period = .today
    defer { appDefaults.set(kept, forKey: "historyPeriod") }
    for hour in 0..<24 {
        for first in Set([0, min(hour, 8)]) {
            let now = midnight.addingTimeInterval(Double(hour) * 3600 + 1800)
            // A wait of 30 minutes in each hour that the chart has.
            let waits = (first...hour).map { h in
                let start = midnight.addingTimeInterval(Double(h) * 3600)
                return WaitInterval(start: start, end: start.addingTimeInterval(1800), state: .ready, source: "codex", rowId: "\(h)", project: "atlas", title: "a")
            }
            let sections = HistorySections(model: AppModel(banner: nil), state: state)
            let host = NSHostingView(rootView: sections.minutesChart(HistorySummary(waits, period: .today, now: now, calendar: .current), now: now)
                .frame(width: width).background(.white).environment(\.colorScheme, .light))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 150)
            host.layoutSubtreeIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let scale = Double(image.pixelsWide) / width
            func color(_ x: Int, _ y: Double) -> NSColor { image.colorAt(x: x, y: Int(y * scale))!.usingColorSpace(.sRGB)! }
            let bars = parts(image.pixelsWide, scale: scale, gap: 0.6) { color($0, 110).saturationComponent > 0.3 }
            let end = try #require(bars.last).upperBound
            let labels = parts(image.pixelsWide, scale: scale, gap: 5) { x in
                Double(x) / scale < end + 20 && stride(from: 136, to: 150, by: 1 / scale).contains { color(x, $0).brightnessComponent < 0.75 }
            }
            func middle(_ part: ClosedRange<Double>) -> Double { (part.lowerBound + part.upperBound) / 2 }
            let places = labels.map { label in bars.firstIndex { abs(middle($0) - middle(label)) < 2 } }
            #expect(bars.count == hour - first + 1 && !places.contains(nil) && places.first == 0 && labels[0].lowerBound > 0.5 && labels.allSatisfy { $0.upperBound - $0.lowerBound < 36 } && (labels.count > 1) == (bars.count > 2), "\(first) to \(hour): bars \(bars), labels \(labels)")
        }
    }
}
