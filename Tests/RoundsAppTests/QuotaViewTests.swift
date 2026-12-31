import AppKit
import SwiftUI
import TestDefaults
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

/// 704 pt and two margins: a grouped form of the system in a wide window.
@Test func aWideWindowMakesThePageWiderOnlyForColumns() {
    #expect(QuotaLayout.maxWidth(widest: 4) == 744)
    for (count, scale) in [(5, 1), (4, 1.3), (6, 1.3)] as [(Int, CGFloat)] {
        #expect(QuotaLayout.hasColumns(count, width: QuotaLayout.maxWidth(widest: count, scale: scale), scale: scale))
    }
}

/// The page in a window off the screen, with one account for each item of `accounts`: its pin, and its limits with their percent left.
@MainActor private final class QuotaPage {
    let store: QuotaStore, state = QuotaPageState()
    private let window: PageWindow, host: NSHostingView<AnyView>

    init(_ accounts: [(pin: String?, limits: [(name: String, left: Double)])], hidden: Set<String> = [], width: CGFloat = 730) throws {
        let items = accounts.enumerated().map { i, account -> [String: Any] in
            var item: [String: Any] = ["provider": "codex", "alias": "Account \(i)", "windows": account.limits.map { ["name": $0.name, "remaining": $0.left] }]
            item["pin"] = account.pin
            return item
        }
        // The page starts a read. It gets no answer, so it changes nothing.
        store = QuotaStore(keys: .init(read: { "test-key" }, save: { _ in }, delete: {}), defaults: MemoryDefaults()) { _ in
            try await Task.sleep(for: .seconds(60))
            throw URLError(.timedOut)
        }
        let reply = try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8))
        store.setDemo(address: try MagpieAddress("https://magpie.example"), reply: reply, readAt: nil, problem: nil)
        for account in reply.accounts where hidden.contains(account.id) { store.setHidden(account, true) }
        let frame = NSRect(x: -20_000, y: 0, width: width, height: 400)
        window = PageWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(QuotaView(store: store, state: state).frame(width: frame.width, height: frame.height)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func close() { window.contentView = nil }

    func draw() throws -> NSBitmapImageRep {
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
    }

    var elements: [Element] {
        Element.turnOn()
        settle()
        return Element(object: host).all
    }

    func row(_ label: String) throws -> Element { try #require(elements.first { $0.label == label }, "\(label)") }

    func press(_ button: String) throws {
        try row(button).press()
        settle()
    }

    func commandDelete() throws {
        settle()
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                   characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)
        _ = window.performKeyEquivalent(with: try #require(key))
        settle()
    }
}

@MainActor private func draw(_ accounts: [[(name: String, left: Double)]], withHidden: Bool) throws -> NSBitmapImageRep {
    let shown = accounts.enumerated().map { (pin: "codex/\($0)" as String?, limits: $1) }
    let page = try QuotaPage(shown + (withHidden ? [("codex/hidden", [("Images", 50), ("5 hours", 50)])] : []), hidden: ["codex/hidden"])
    defer { page.close() }
    return try page.draw()
}

/// The left edge, in points, of what differs between two drawings.
private func leftEdge(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> CGFloat {
    let (p, q) = (try #require(a.bitmapData), try #require(b.bitmapData)), pixel = a.bitsPerPixel / 8
    let x = (0..<a.pixelsWide).first { x in
        (0..<a.pixelsHigh).contains { y in (0..<pixel).contains { p[y * a.bytesPerRow + x * pixel + $0] != q[y * b.bytesPerRow + x * pixel + $0] } }
    }
    return CGFloat(try #require(x)) * a.size.width / CGFloat(a.pixelsWide)
}

/// Changes one heading, then one value: each time, only that text differs. The columns are 99 pt apart.
@Test(arguments: [["7 days"], ["5 hours", "Balance"], ["Balance"], ["5 hours", "7 days", "Balance"]], [false, true])
@MainActor func eachValueIsUnderItsHeadingWhenAnAccountLacksALimit(has: [String], withHidden: Bool) throws {
    func page(_ name: String = "", as heading: String = "", left: Double = 70) throws -> NSBitmapImageRep {
        try draw([["5 hours", "7 days", "Balance"], has].enumerated().map { i, names in
            names.map { ($0 == name && !heading.isEmpty ? heading : $0, i == 1 && $0 == name ? left : 70) }
        }, withHidden: withHidden)
    }
    let plain = try page()
    for name in has {
        let place = 204.0 + 99 * Double(["5 hours", "7 days", "Balance"].firstIndex(of: name)!)
        let heading = try leftEdge(plain, page(name, as: "Month")), value = try leftEdge(plain, page(name, left: 20))
        #expect(abs(heading - value) < 4, "\(name): heading at \(heading), value at \(value)")
        #expect(abs(value - place) < 10, "\(name): value at \(value), not at \(place). A column of the hidden account moves it.")
    }
}

@Test @MainActor func theRowsStayInTheCentreOfAWideWindow() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])], width: 1470)
    defer { page.close() }
    let row = try page.row("Account 0, Has quota").frame
    #expect(abs(row.midX - (-20_000 + 1470 / 2)) < 1 && (690...704).contains(row.width), "\(row)")
}

@Test @MainActor func aHiddenLastAccountHasAWayBack() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])])
    defer { page.close() }
    page.state.selection = "codex/1"
    try page.commandDelete()
    #expect(page.elements.contains { $0.text == "The Account Is Hidden" })
    page.state.folded = ["codex"]
    try page.press("Show 1 Hidden")
    _ = try page.row("Account 0, Hidden")
    _ = try page.row("Codex, 1 hidden")
    page.state.selection = "codex/1"
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty && !page.state.showsHidden)
    #expect(try page.row("Account 0, Has quota").valueWords == "7 days 70% left")
}

@Test @MainActor func commandDeleteHidesTheSelectedRowAndNotTheRowUnderThePointer() throws {
    let page = try QuotaPage((0..<3).map { ("codex/\($0)", [("7 days", 70)]) })
    defer { page.close() }
    page.state.hovered = "codex/0"
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty)
    page.state.selection = "codex/1"
    try page.commandDelete()
    #expect(page.store.hidden == ["codex/1"] && page.state.selection == "codex/2")
    _ = try page.row("Codex, 2, 1 hidden")
    try page.commandDelete()
    #expect(page.store.hidden == ["codex/1", "codex/2"] && page.state.selection == "codex/0")
}

@Test @MainActor func commandDeleteDoesNotHideASelectedRowInAFoldedCard() throws {
    let page = try QuotaPage((0..<2).map { ("codex/\($0)", [("7 days", 70)]) })
    defer { page.close() }
    page.state.selection = "codex/1"
    page.state.folded = ["codex"]
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty)
    page.state.folded = []
    try page.commandDelete()
    #expect(page.store.hidden == ["codex/1"])
}

@Test @MainActor func anAccountWithNoFixedIDHasNoHide() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)]), (nil, [("7 days", 70)])])
    defer { page.close() }
    #expect(try page.row("Account 0, Has quota").actions == ["Hide Account"])
    let row = try page.row("Account 1, Has quota")
    #expect(row.actions.isEmpty && row.help.contains("no fixed ID"))
    page.state.selection = "codex"
    #expect(page.state.selected(page.store.reply!.sections())?.name == "Account 1")
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty)
}
