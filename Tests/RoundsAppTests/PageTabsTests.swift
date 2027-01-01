import AppKit
@testable import Rounds
import RoundsUI
import SwiftUI
import TestDefaults
import Testing

@MainActor private func window(_ view: some View, width: Double) -> (PageWindow, NSHostingView<AnyView>) {
    let frame = NSRect(x: -4000, y: -4000, width: width, height: 200)
    let window = PageWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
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
        defer { window.close() }
        let menu = Element(object: host).all.first { $0.role == "AXPopUpButton" }, control = views(host).compactMap { $0 as? NSSegmentedControl }.first
        #expect((menu != nil) == isMenu && (control != nil) == !isMenu, "\(width)")
        if let control { #expect((0..<3).map { control.label(forSegment: $0) } == ["Auto Review: On", "Auto Merge: Off", "Schedule"] && control.selectedSegment == 1) }
        if let menu { #expect(menu.text == "Auto Merge: Off", "\(menu.label)") }
        heights.append(host.fittingSize.height)
    }
    #expect(heights[0] == heights[1])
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
    defer {
        window.close()
        // The end of the edit leaves a block that stops the run loop. After the test it stops the loop of the process, which then ends with status 0 and runs no more tests.
        RunLoop.main.run(until: Date() + 0.1)
    }
    window.identifier = NSUserInterfaceItemIdentifier(SettingsState.windowID)
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)
    #expect(window.firstResponder is NSText)
    state.page = .pill
    #expect(!(window.firstResponder is NSText))
}
