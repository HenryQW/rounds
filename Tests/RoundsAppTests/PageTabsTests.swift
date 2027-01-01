import AppKit
@testable import Rounds
import RoundsUI
import SwiftUI
import TestDefaults
import Testing

/// Deferred: a window that the window server knows gets a "moved" event from it, which stops the main run loop. Between two tests that
/// ends the process with status 0, and no later test runs.
@MainActor private func window(_ view: some View, width: Double) -> (PageWindow, NSHostingView<AnyView>) {
    let frame = NSRect(x: -20_000, y: 0, width: width, height: 200)
    let window = PageWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: AnyView(view.frame(width: width)))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date() + 0.1)
    return (window, host)
}

@MainActor private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

@MainActor @Test func tabsThatDoNotFitBecomeAMenuOfTheSameHeight() {
    let tabs = [PageTab("review", "Auto Review", isOn: true), PageTab("merge", "Auto Merge", isOn: false), PageTab("schedule", "Schedule")]
    Element.turnOn()
    var heights: [Double] = []
    for (width, isMenu) in [(700.0, false), (260, true)] {
        let (window, host) = window(PageTabs("Automation", tabs, selection: .constant("merge")), width: width)
        defer { window.contentView = nil }
        let menu = Element(object: host).all.first { $0.role == "AXPopUpButton" }, control = views(host).compactMap { $0 as? NSSegmentedControl }.first
        #expect((menu != nil) == isMenu && (control != nil) == !isMenu, "\(width)")
        if let control { #expect((0..<3).map { control.label(forSegment: $0) } == ["Auto Review: On", "Auto Merge: Off", "Schedule"] && control.selectedSegment == 1) }
        if let menu { #expect(menu.text == "Auto Merge: Off", "\(menu.label)") }
        heights.append(host.fittingSize.height)
    }
    #expect(heights[0] == heights[1])
}

/// At the least width of the window, the three rules have their states beside the menu of Schedule.
@MainActor @Test func theStatesBesideTheMenuStayInTheHeightOfTheTabs() throws {
    let tabs = [PageTab("review", "Auto Review", isOn: false), PageTab("merge", "Auto Merge", isOn: false), PageTab("workflow", "Workflow", isOn: false),
                PageTab("schedule", "Schedule")]
    Element.turnOn()
    let (window, host) = window(PageTabs("Automation", tabs, selection: .constant("schedule")), width: 370)
    defer { window.contentView = nil }
    let all = Element(object: host).all, menu = try #require(all.first { $0.role == "AXPopUpButton" }).frame
    let states = all.filter { ($0.label + $0.text).contains(": Off") }
    #expect(states.map { $0.label + $0.text } == ["Auto Review: Off\nAuto Merge: Off", "Workflow: Off"])
    for state in states { #expect(state.frame.height <= 26 && abs(state.frame.midY - menu.midY) <= 1 && state.frame.maxX <= window.frame.maxX - 20, "\(state.frame) \(menu)") }
}

/// The window asks for the height of its content at the least width. A line with no limit then makes the page higher than the window.
@MainActor @Test func aLongLineUnderTheTitleStaysLowInANarrowPage() {
    let line = "Next pass in 4 min · Last pass 9:35 PM · Failed: gh: HTTP 502 from api.github.com"
    let heights = [nil, line].map { line in
        let view = PageTabs("Automation", [PageTab("review", "Auto Review"), PageTab("merge", "Auto Merge")], selection: .constant("merge"), line: line)
        return NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: 1, height: 1000)).height
    }
    #expect(heights[1] - heights[0] < 40, "\(heights)")
}

/// A number field saves only when its edit ends, which a page that goes does not do.
@MainActor @Test func aTabChangeEndsTheEditOfATextField() {
    let state = SettingsState(defaults: MemoryDefaults(), houseRules: true)
    state.page = .filters
    let (window, _) = window(EmptyView(), width: 300)
    defer { window.contentView = nil }
    window.identifier = NSUserInterfaceItemIdentifier(SettingsState.windowID)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)
    #expect(window.firstResponder is NSText)
    state.page = .pill
    #expect(!(window.firstResponder is NSText))
}
