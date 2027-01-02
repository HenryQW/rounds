import AppKit
@testable import AutoGit
@testable import AutoGitCore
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

/// A limit that is too low takes the tabs away and shows no menu (WIN-2). The sum of these widths is what a real toolbar needs: with
/// the rules on, the tabs came at 628 pt with no name and at 706 pt with it.
@MainActor @Test func eachLimitHasRoomForTheLongestStateBesideTheTabsOfEachPage() {
    func width(_ view: some View) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.width }
    let now = Date(), failed = PassSummary(id: 1, started: now, finished: now, source: .app, trigger: .schedule, dryRun: false, error: "gh", counts: [:])
    let problems = [nil, GitHubState.notInstalled, .notSignedIn, .failed("")].map { $0?.statusWarning }
    var states: [(isOn: Bool, line: StatusLine)] = []
    for isOn in [true, false] {
        for passRunning in [true, false] {
            for last in [nil, failed] {
                for recordError in [nil, "locked"] {
                    states += problems.map {
                        (isOn, StatusLine(isOn: isOn, passRunning: passRunning, due: now, now: now, problem: $0, recordError: recordError, last: last))
                    }
                }
            }
        }
    }
    #expect(Set(states.map(\.line.word)).isSuperset(of: ["Running", "Pass Failed", "Stopped", "Stopped, failed", "Needs Sign-In", "Record Error", "gh not found"]))
    // "Off" is wider than "On".
    let withState: Set<SettingsPage> = [.autoApprove, .autoMerge, .workflow, .awake, .dark]
    // Connection and Refresh, measured in a real window.
    let quotaButtons = 101.0
    let tabs = PageRow.all.filter(\.hasTabs).map { row in
        width(PageTabs(row.title, row.pages.map { PageTab($0, $0.title, isOn: withState.contains($0) ? false : nil) }, selection: .constant(row.id)))
            + (row.pages.contains(.quota) ? quotaButtons : 0)
    }.max()!
    for (isNarrow, limit) in [(true, ToolbarRoom.tabs), (false, ToolbarRoom.name)] {
        let state = states.map { state in
            width(HStack(spacing: Space.sm) {
                AutoGitStateLine.toolbarText(state.line, isNarrow: isNarrow)
                Button(AutoGitStateLine.buttonTitle(isOn: state.isOn)) {}.buttonStyle(.bordered).controlSize(.small)
            })
        }.max()!
        #expect(state + tabs <= limit, "state \(state), tabs \(tabs)")
    }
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
