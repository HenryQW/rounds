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

@MainActor private let rules = [PageTab("review", "Auto Review", isOn: true), PageTab("merge", "Auto Merge", isOn: false), PageTab("schedule", "Schedule")]

/// The system draws the glass and VoiceOver says "tab" only for the role `tabs`.
@MainActor @Test func theTabsAreTheTabControlOfTheSystemWithTheirStatesAsWords() throws {
    let (window, host) = window(PageTabs("Automation", rules, selection: .constant("merge")), width: 700)
    defer { window.contentView = nil }
    let control = try #require(views(host).compactMap { $0 as? NSSegmentedControl }.first)
    #expect(control.role == .tabs && control.accessibilityLabel() == "Automation tabs")
    #expect((0..<3).map { control.label(forSegment: $0) } == ["Auto Review: On", "Auto Merge: Off", "Schedule"] && control.selectedSegment == 1)
}

@MainActor @Test func aNarrowWindowHasTheTabsAsAMenuWithTheStateOfTheOpenPage() throws {
    Element.turnOn()
    let (window, host) = window(PageTabs("Automation", rules, selection: .constant("merge"), isMenu: true), width: 260)
    defer { window.contentView = nil }
    #expect(views(host).allSatisfy { !($0 is NSSegmentedControl) })
    #expect(try #require(Element(object: host).all.first { $0.role == "AXPopUpButton" }).text == "Auto Merge: Off")
}

/// The default window, without the sidebar, has room for the tabs and all the words; the least window has not.
@Test func theDefaultWindowHasRoomForTheTabsAndTheLeastWindowHasTheMenu() {
    #expect(ToolbarRoom(960 - 230) == .wide)
    #expect(ToolbarRoom(600 - 230) == .small)
}

@MainActor @Test func aClickOnATabOpensItsPage() throws {
    var open = "merge"
    let (window, host) = window(PageTabs("Automation", rules, selection: Binding(get: { open }, set: { open = $0 })), width: 700)
    defer { window.contentView = nil }
    let control = try #require(views(host).compactMap { $0 as? NSSegmentedControl }.first)
    control.selectedSegment = 2
    control.sendAction(control.action, to: control.target)
    #expect(open == "schedule")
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
