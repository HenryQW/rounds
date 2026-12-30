import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
@testable import RoundsUI
import SwiftUI
import Testing

/// Show Setting of the flow charts (SET-13), pressed in a window with the real settings page. SwiftUI puts its views in the
/// accessibility tree only for an app that asks for it; the tree of the own process needs no permission.
@MainActor private struct Element {
    let object: NSObject

    private func value(_ key: String) -> Any? { object.responds(to: Selector((key))) ? object.value(forKey: key) : nil }
    var isButton: Bool { value("accessibilityRole") as? String == "AXButton" }
    var label: String { (value("accessibilityLabel") as? String ?? "") + (value("accessibilityTitle") as? String ?? "") }
    var help: String { value("accessibilityHelp") as? String ?? "" }
    var frame: NSRect { (value("accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    func press() { _ = object.perform(Selector(("accessibilityPerformPress"))) }
    var buttons: [Element] {
        (isButton ? [self] : []) + (value("accessibilityChildren") as? [NSObject] ?? []).flatMap { Element(object: $0).buttons }
    }
}

@MainActor private final class KeyWindow: NSWindow {
    // A test run is not the active app, so its window never gets the keyboard focus.
    override var isKeyWindow: Bool { true }
}

@MainActor private func scrollViews(_ view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
}

/// The focus of some controls shows nothing, for example of a plain text field. A text field says if it draws a ring; each
/// other view that draws one has a ring view of SwiftUI, of its size.
@MainActor private func drawsRing(_ window: NSWindow, around place: NSRect) -> Bool {
    if let editor = window.firstResponder as? NSText { return (editor.delegate as? NSView)?.focusRingType != NSFocusRingType.none }
    func rings(_ view: NSView) -> [NSView] { (view.className.hasSuffix("FocusRingView") ? [view] : []) + view.subviews.flatMap(rings) }
    return rings(window.contentView!).contains {
        let frame = window.convertToScreen($0.convert($0.bounds, to: nil))
        return !$0.isHiddenOrHasHiddenAncestor && abs(frame.midX - place.midX) < 2 && abs(frame.midY - place.midY) < 2 && abs(frame.height - place.height) < 4
    }
}

/// Suspends in place of a nested run loop, which would hold back the blocks of the main queue.
@MainActor private func wait(until done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(3)
    while !done() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

private func config(_ change: (inout ConfigFields) -> Void) -> ConfigFields {
    var c = ConfigFields()
    change(&c)
    return c
}

private func review(_ c: inout ConfigFields) {
    c.approve.authors = ["alice"]
    c.approve.requestAuthors = ["bob"]
    c.approve.owners = ["acme"]
    c.approve.repos = ["acme/api"]
    c.approve.excludeBases = ["main"]
    c.approve.skipKeywords = ["wip"]
    c.approve.skipPaths = ["infra/**"]
}

private func merge(_ c: inout ConfigFields) {
    c.merge.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "go")]
    (c.merge.stagingPaused, c.merge.requireLabel, c.merge.deleteBranch) = (true, "ready", true)
}

private let pages: [(AutoGitSettingsPage, ConfigFields)] = [
    (.autoApprove, config { review(&$0) }),
    (.autoApprove, config { review(&$0); $0.approve.reviewer = "bot:Checker" }),
    (.autoApprove, config { $0.approve.enabled = false }),
    (.autoApprove, config { review(&$0); ($0.approve.authors, $0.approve.requestAuthors) = ([], []) }),
    (.autoApprove, config { review(&$0); $0.approve.reviewer = ApproveSettings.noBot }),
    (.autoMerge, config { merge(&$0); $0.merge.enabled = true }),
    (.autoMerge, config { merge(&$0) }),
    (.workflow, config { $0.events = EventSettings(command: Orca.command, routes: [EventRoute(repo: "acme/*", recipient: "bot:Builder", events: [.merged, .blocked])]) }),
    (.workflow, config { _ in }),
]

/// The parts of the chart of a page that have Show Setting.
private func chartParts(_ page: AutoGitSettingsPage, _ fields: ConfigFields) -> [FlowChart.Part] {
    let chart: FlowChart = switch page {
    case .autoApprove: .autoReview(fields)
    case .autoMerge: .autoMerge(fields)
    default: .workflow(fields)
    }
    return (chart.starts + [chart.clock] + chart.checks.map(\.part) + [chart.end, chart.next, chart.other].compactMap(\.self)).filter { $0.setting != nil }
}

@Test func pagesPressEachSetting() {
    #expect(Set(pages.flatMap { chartParts($0, $1) }.compactMap(\.setting)) == Set(FlowSetting.allCases.map(\.rawValue)))
}

private let small = NSSize(width: 420, height: 420)
/// Here a page can fit, so a scroll shows nothing and only the focus shows the setting.
private let large = NSSize(width: 800, height: 1300)

/// Each button of each chart closes its popover, and its setting then has the focus and its ring, in view and not under the top bar.
@MainActor @Test(arguments: [(small, 1), (small, 5), (small, 7)] + pages.indices.map { (large, $0) })
func showSettingShowsItsSetting(_ size: NSSize, _ index: Int) async throws {
    let (page, fields) = pages[index]
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = folder.appending(path: "settings").path
    let model = SettingsModel(defaults: try #require(UserDefaults(suiteName: name)), importing: folder.appending(path: "config.json"))
    let workflow = WorkflowModel(store: SharedStore(path: folder.appending(path: "auto-git.sqlite")))
    let host = NSHostingView(rootView: SettingsView(model: model, workflow: workflow, content: .page(page)).transaction { $0.disablesAnimations = true })
    let window = KeyWindow(contentRect: NSRect(origin: .zero, size: large), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    // The page scrolls under the top bar, as in the Rounds window.
    window.toolbar = NSToolbar()
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFrontRegardless()
    defer {
        window.contentView = nil
        window.orderOut(nil)
        model.defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
    _ = (NSApplication.shared as NSObject).perform(Selector(("accessibilitySetValue:forAttribute:")), with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString)

    // The page reads the stored settings when it appears.
    #expect(await wait { !scrollViews(host).isEmpty })
    try model.save { $0 = fields }
    // At the small size, the resize must turn the wide chart into one column.
    window.setContentSize(size)

    let parts = chartParts(page, model.fields)
    #expect(!parts.isEmpty)
    #expect(await wait { Element(object: host).buttons.contains { $0.help == parts[0].phrase } })
    let scroll = try #require(scrollViews(host).max { $0.frame.height < $1.frame.height })
    func popover() -> NSWindow? { NSApp.windows.first { $0 !== window && $0.isVisible && $0.parent === window } }

    /// The top of each setting in the page, to see that two settings do not show the same place.
    var tops: [String: CGFloat] = [:]
    for part in parts {
        window.makeFirstResponder(nil)
        func tile() throws -> Element { try #require(Element(object: host).buttons.first { $0.help == part.phrase }, "\(part.title)") }
        // A popover opens only from a tile that is in view.
        let up = window.convertToScreen(host.convert(host.safeAreaRect, to: nil)).midY - (try tile().frame.midY)
        let end = scroll.documentVisibleRect.height - scroll.contentInsets.bottom
        let y = min(scroll.documentVisibleRect.minY + up, (scroll.documentView?.frame.height ?? 0) - end)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(y, -scroll.contentInsets.top)))
        scroll.reflectScrolledClipView(scroll.contentView)
        try tile().press()
        var button: Element?
        #expect(await wait {
            button = popover()?.contentView.flatMap { Element(object: $0).buttons.first { $0.label.hasPrefix("Show Setting") } }
            return button != nil
        }, "\(part.title)")
        button?.press()
        #expect(await wait { popover() == nil }, "\(part.title)")

        var place = NSRect.zero, looks = 0
        // Wait for the scroll to stop.
        let shown = await wait {
            guard let focused = window.accessibilityFocusedUIElement as? NSObject, focused !== window, focused !== host else { return false }
            let now = Element(object: focused).frame
            (place, looks) = (now, now == place ? looks + 1 : 0)
            return looks >= 5 && !now.isEmpty && window.convertToScreen(host.convert(host.safeAreaRect, to: nil)).insetBy(dx: -1, dy: -1).contains(now)
        }
        #expect(shown, "\(page) \(part.title): \(place)")
        #expect(drawsRing(window, around: place), "\(page) \(part.title)")
        tops[part.setting!] = place.maxY - scroll.documentVisibleRect.minY
    }
    #expect(Set(tops.values).count == tops.count, "\(tops)")
}
