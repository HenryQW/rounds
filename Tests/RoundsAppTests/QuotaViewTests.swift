import AppKit
import RoundsUI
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
    #expect(try words(["remaining": 0.0, "resetsAt": soon]).line?.hasPrefix("back ") == true)
    #expect(try words(["remaining": 5.0, "resetsAt": soon]).line?.hasPrefix("resets ") == true)
    #expect(try words(["remaining": 5.0]).line == nil)
}

/// At 20:07 on Friday 1 January 2027 in Singapore, where the next day starts at 16:00 UTC.
@Test(arguments: [
    ("2027-01-01T15:59:00Z", "11:59 PM"), ("2027-01-01T16:00:00Z", "Sat 12:00 AM"), ("2027-01-01T17:00:00Z", "Sat 1:00 AM"),
    ("2027-01-02T11:00:00Z", "Sat 7:00 PM"), ("2027-01-02T12:07:00Z", "Sat, Jan 2"), ("2027-01-06T11:00:00Z", "Wed, Jan 6"),
]) func aResetThatIsNotTodayShowsItsDay(resetsAt: String, text: String) throws {
    let now = try Date("2027-01-01T12:07:00Z", strategy: .iso8601), zone = try #require(TimeZone(identifier: "Asia/Singapore"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let style = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: zone)
    for (left, verb) in [(0.0, "back "), (5, "resets ")] {
        let limit = try #require(QuotaLimit(window: ["name": "5 hours", "remaining": left, "resetsAt": resetsAt]))
        // The system puts a narrow space before AM and PM.
        #expect(QuotaWords(limit, now: now, style: style).line?.replacing("\u{202F}", with: " ") == verb + text)
    }
}

/// The page is the window without the sidebar (230 pt), and without a scroll bar that always shows (17 pt).
@Test func theLimitsAreInColumnsOnlyWhenTheyFit() {
    #expect(QuotaLayout.hasColumns(4, width: 960 - 230 - 17))
    #expect(!QuotaLayout.hasColumns(5, width: 960 - 230))
    #expect(!QuotaLayout.hasColumns(4, width: 960 - 230, scale: 1.3))
    #expect(!QuotaLayout.hasColumns(1, width: 600 - 230))
}

@Test func theWidestPageHasColumnsForSixLimits() {
    let width = PageLayout.card + 2 * PageLayout.margin
    for (count, scale) in [(6, 1), (4, 1.3)] as [(Int, CGFloat)] { #expect(QuotaLayout.hasColumns(count, width: width, scale: scale)) }
}

/// The page in a window off the screen, with one account for each item of `accounts`: its pin, and its limits with their percent left.
@MainActor private final class QuotaPage {
    let store: QuotaStore, state = QuotaPageState()
    private let window: PageWindow, host: NSHostingView<AnyView>

    init(_ accounts: [(pin: String?, limits: [(name: String, left: Double)])], resetsAt: [Date?] = [], hidden: Set<String> = [], width: CGFloat = 730, refreshKey: Bool = true, name: String = "Account 0") throws {
        let items = accounts.enumerated().map { i, account -> [String: Any] in
            var item: [String: Any] = ["provider": "codex", "alias": i == 0 ? name : "Account \(i)", "windows": zip(account.limits, resetsAt + [Date?](repeating: nil, count: account.limits.count)).map { limit, resetsAt in
                var window: [String: Any] = ["name": limit.name, "remaining": limit.left]
                window["resetsAt"] = resetsAt?.formatted(.iso8601)
                return window
            }]
            item["pin"] = account.pin
            item["user"] = account.pin
            item["readAt"] = now.addingTimeInterval(-600).formatted(.iso8601)
            return item
        }
        // The page starts a read. It gets no answer, so it changes nothing.
        store = QuotaStore(keys: .init(read: { $0.account == "magpie" ? "test-key" : refreshKey ? "https://magpie.example\ntest-refresh" : nil }, save: { _, _ in }, delete: { _ in }), defaults: MemoryDefaults()) { _ in
            try await Task.sleep(for: .seconds(60))
            throw URLError(.timedOut)
        }
        let reply = try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8))
        store.setDemo(address: try MagpieAddress("https://magpie.example"), reply: reply, readAt: nil, problem: nil, refreshKey: refreshKey ? .set : .none)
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

    func commandDelete() throws { try key("\u{7F}", .command, code: 51) }
    func optionCommandR(isRepeat: Bool = false) throws { try key("r", [.command, .option], code: 15, isRepeat: isRepeat) }

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags, code: UInt16, isRepeat: Bool = false) throws {
        settle()
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code))
        state.currentEvent = { key }
        _ = window.performKeyEquivalent(with: key)
        settle()
    }

    /// Without a `result`, the refresh of `target` still runs.
    func show(_ target: RefreshTarget?, _ result: QuotaResult? = nil, failures: [String] = []) throws {
        let reply = try #require(store.reply)
        let outcome = target.flatMap { target in
            result.map { result in QuotaOutcome(target: target, time: now, failures: failures, results: target.accounts(in: reply).map { QuotaRefreshed(account: $0, result: result) }) }
        }
        store.setDemo(address: try MagpieAddress("https://magpie.example"), reply: reply, readAt: nil, problem: nil, refreshing: outcome == nil ? target : nil, outcome: outcome)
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

/// Changes one heading, then one value: each time, only that text differs. The columns are 96 pt apart.
@Test(arguments: [["7 days"], ["5 hours", "Balance"], ["Balance"], ["5 hours", "7 days", "Balance"]], [false, true])
@MainActor func eachValueIsUnderItsHeadingWhenAnAccountLacksALimit(has: [String], withHidden: Bool) throws {
    func page(_ name: String = "", as heading: String = "", left: Double = 70) throws -> NSBitmapImageRep {
        try draw([["5 hours", "7 days", "Balance"], has].enumerated().map { i, names in
            names.map { ($0 == name && !heading.isEmpty ? heading : $0, i == 1 && $0 == name ? left : 70) }
        }, withHidden: withHidden)
    }
    let plain = try page()
    for name in has {
        let place = 192.0 + 96 * Double(["5 hours", "7 days", "Balance"].firstIndex(of: name)!)
        let heading = try leftEdge(plain, page(name, as: "Month")), value = try leftEdge(plain, page(name, left: 20))
        #expect(abs(heading - value) < 4, "\(name): heading at \(heading), value at \(value)")
        #expect(abs(value - place) < 10, "\(name): value at \(value), not at \(place). A column of the hidden account moves it.")
    }
}

@Test @MainActor func theRowsStayAtTheLeftOfAWideWindow() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])], width: 1470)
    defer { page.close() }
    let row = try page.row("Account 0, Has quota").frame
    #expect((-20_000 ... -19_990 + PageLayout.margin).contains(row.minX) && (946...960).contains(row.width), "\(row)")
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
    #expect(try page.row("Account 0, Has quota").valueWords.hasPrefix("7 days 70% left,"))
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
    #expect(try page.row("Account 0, Has quota").actions.sorted() == ["Hide Account", "Refresh Account"])
    let row = try page.row("Account 1, Has quota")
    #expect(row.actions.isEmpty && row.help.contains("no fixed ID"))
    page.state.selection = "codex"
    #expect(page.state.selected(page.store.reply!.sections())?.name == "Account 1")
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty)
}

/// The box, in points from the top left, of what differs between two drawings.
private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> NSRect {
    let (p, q) = (try #require(a.bitmapData), try #require(b.bitmapData)), pixel = a.bitsPerPixel / 8, scale = a.size.width / CGFloat(a.pixelsWide)
    var box = NSRect.null
    for y in 0..<min(a.pixelsHigh, b.pixelsHigh) {
        for x in 0..<a.pixelsWide where (0..<pixel).contains(where: { p[y * a.bytesPerRow + x * pixel + $0] != q[y * b.bytesPerRow + x * pixel + $0] }) {
            box = box.union(NSRect(x: CGFloat(x) * scale, y: CGFloat(y) * scale, width: scale, height: scale))
        }
    }
    return box
}

/// At 400 pt the limits are in a grid, and these accounts have no plan, so a name has no line under it.
@Test(arguments: [730, 400] as [CGFloat]) @MainActor func aRefreshMovesNothing(width: CGFloat) throws {
    let page = try QuotaPage([("codex/1", [("5 hours", 70), ("7 days", 70)]), ("codex/2", [("5 hours", 70), ("7 days", 70)])], width: width)
    defer { page.close() }
    let labels = ["Codex, 2", "Account 0, Has quota", "Account 1, Has quota"]
    let account = RefreshTarget.account(try #require(page.store.reply?.accounts.first))
    func frames() throws -> [NSRect] { try labels.map { try page.row($0).frame } }
    func card() throws -> NSBitmapImageRep { try crop(page.draw(), from: 400 - page.row(labels[0]).frame.maxY) }
    let places = try frames(), plain = try card()
    for (target, result) in [(account, nil), (account, .notUpdated), (account, .updated), (account, .justUpdated), (.service("codex"), nil)] as [(RefreshTarget, QuotaResult?)] {
        try page.show(target, result)
        #expect(try frames() == places)
        let changed = try difference(plain, card())
        if result == .updated { #expect(changed.isNull); continue }
        #expect(!changed.isNull && changed.minX > width - 100 - PageLayout.margin - PageLayout.inset, "\(target) \(String(describing: result)): \(changed)")
    }
    let long = String(repeating: "A long sentence on what failed. ", count: 6)
    for (result, failures) in [(nil, []), (.notUpdated, []), (.notUpdated, [long])] as [(QuotaResult?, [String])] {
        try page.show(.all, result, failures: failures)
        #expect(try frames() == places)
    }
    // The page cuts the line, so its help and VoiceOver have all of it.
    #expect(page.elements.contains { ($0.label + $0.text).contains(long + " No account updated.") })
}

/// The least and the most brightness, 0 to 255, in a box from the top left.
private func brightness(_ image: NSBitmapImageRep, in box: NSRect) -> ClosedRange<Int> {
    let scale = CGFloat(image.pixelsWide) / image.size.width
    var values: [Int] = []
    for y in Int(box.minY * scale)..<Int(box.maxY * scale) {
        for x in Int(box.minX * scale)..<Int(box.maxX * scale) {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            values.append(Int(255 * (0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent)))
        }
    }
    return (values.min() ?? 0)...(values.max() ?? 0)
}

@Test @MainActor func theSpinnerIsLighterThanTheFillOfASelectedRow() throws {
    let host = NSHostingView(rootView: ZStack { Color(nsColor: .selectedContentBackgroundColor); QuotaReading() }
        .environment(\.backgroundProminence, .increased).environment(\.colorScheme, .light).frame(width: 100, height: 20))
    let window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: 100, height: 20), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil }
    let end = Date().addingTimeInterval(3)
    var fill = 0...0, marks = 0...0
    // Its marks get light in turn.
    repeat {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        fill = brightness(image, in: NSRect(x: 1, y: 1, width: 4, height: 4))
        marks = brightness(image, in: NSRect(x: 20, y: 3, width: 12, height: 14))
    } while marks.upperBound <= fill.upperBound + 80 && Date() < end
    #expect(marks.upperBound > fill.upperBound + 80 && marks.lowerBound > fill.lowerBound - 10, "fill \(fill), spinner \(marks)")
}

@Test(arguments: [730, 400] as [CGFloat], [false, true]) @MainActor func aLongNameStaysOnItsLine(width: CGFloat, isHidden: Bool) throws {
    // Narrow letters: the cut name then fills its room, so the gap after it shows.
    let long = "aa" + String(repeating: "i", count: 60)
    func draw(_ name: String, left: Double = 70) throws -> (image: NSBitmapImageRep, frame: NSRect) {
        let page = try QuotaPage([("codex/1", [("7 days", left)]), ("codex/2", [("7 days", 70)])], hidden: isHidden ? ["codex/1"] : [], width: width, name: name)
        defer { page.close() }
        page.state.showHidden(isHidden, try #require(page.store.reply).sections(hidden: page.store.hidden))
        return (try page.draw(), try page.row("\(name), \(isHidden ? "Hidden" : "Has quota")").frame)
    }
    // The rows are in the order of the names, and both of these come before "Account 1".
    let plain = try draw("A"), other = try draw(long)
    #expect(plain.frame == other.frame)
    if width < 480 || isHidden { return }
    let name = try difference(plain.image, other.image), value = try difference(plain.image, draw("A", left: 20).image)
    #expect(name.width > 90 && name.maxX + 12 <= value.minX, "name \(name), value \(value)")
}

/// The longest heading and the longest reset, a weekday and a time, keep the gap of the bars to the next column.
@Test @MainActor func aLongHeadingAndALongResetStayInTheirColumn() throws {
    let resets = now.addingTimeInterval(23.5 * 3600)
    // The second limit has a long reset in each picture, so the heights are the same.
    func draw(_ name: String, resetsAt: Date?, second: Double = 70) throws -> NSBitmapImageRep {
        let page = try QuotaPage([("copilot/1", [(name, 70), ("Chat requests", second)])], resetsAt: [resetsAt, resets])
        defer { page.close() }
        return try page.draw()
    }
    let plain = try draw("Premium requests", resetsAt: resets), next = try difference(plain, draw("Premium requests", resetsAt: resets, second: 20)).minX
    let heading = try difference(plain, draw("Regular messages", resetsAt: resets)), reset = try difference(plain, draw("Premium requests", resetsAt: nil))
    #expect(heading.width > 40 && heading.maxX + 12 <= next, "heading \(heading), next \(next)")
    #expect(reset.width > 40 && reset.maxX + 12 <= next, "reset \(reset), next \(next)")
}

@Test @MainActor func theHelpOfANameIsTheFullName() {
    let long = "a-very-long-account-name@example.com", window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: 132, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: QuotaName(name: long, line: "Max", isQuiet: false).frame(width: 132))
    window.contentView = host
    defer { window.contentView = nil }
    Element.turnOn()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    #expect(Element(object: host).all.contains { $0.help == long })
}

private func crop(_ image: NSBitmapImageRep, from top: CGFloat) throws -> NSBitmapImageRep {
    let scale = CGFloat(image.pixelsWide) / image.size.width, y = top * scale
    let cut = try #require(image.cgImage?.cropping(to: CGRect(x: 0, y: y, width: CGFloat(image.pixelsWide), height: CGFloat(image.pixelsHigh) - y)))
    let part = NSBitmapImageRep(cgImage: cut)
    part.size = NSSize(width: image.size.width, height: image.size.height - top)
    return part
}

@Test @MainActor func aRefreshSaysAtTheAccountHowItEnded() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)]), ("codex/2", [("7 days", 70)])], hidden: ["codex/2"])
    defer { page.close() }
    let account = RefreshTarget.account(try #require(page.store.reply?.accounts.first))
    func words() throws -> String { try #require(page.row("Account 0, Has quota").valueWords.components(separatedBy: ", ").last) }
    #expect(try page.row("Account 0, Has quota").actions.contains("Refresh Account"))
    try page.show(account)
    #expect(try words() == "Reading")
    #expect(try !page.row("Account 0, Has quota").actions.contains("Refresh Account"))
    for (target, result, mark) in [(account, .notUpdated, "Not updated"), (.all, .notAsked, "Not asked"), (account, .justUpdated, "Just updated")] as [(RefreshTarget, QuotaResult, String)] {
        try page.show(target, result)
        #expect(try words() == mark)
    }
    for (target, result, failures) in [(.all, .justUpdated, []), (account, .updated, []), (account, .justUpdated, ["It failed."])] as [(RefreshTarget, QuotaResult, [String])] {
        try page.show(target, result, failures: failures)
        #expect(try words().hasSuffix("ago"))
    }
    page.state.showHidden(true, page.store.reply!.sections(hidden: page.store.hidden))
    try page.show(.all, .notUpdated)
    #expect(try page.row("Account 1, Hidden").valueWords == "Not updated")
    #expect(try page.row("Account 1, Hidden").actions.sorted() == ["Refresh Account", "Unhide Account"])
}

@Test @MainActor func optionCommandRRefreshesTheSelectedRowOrHeading() throws {
    func refreshed(_ select: (QuotaPageState, [QuotaSection]) -> Void, isRepeat: Bool = false) throws -> RefreshTarget? {
        let page = try QuotaPage([("codex/1", [("7 days", 70)]), ("codex/2", [("7 days", 70)])])
        defer { page.close() }
        select(page.state, try #require(page.store.reply).sections())
        try page.optionCommandR(isRepeat: isRepeat)
        return page.store.refreshing
    }
    #expect(try refreshed { _, _ in } == nil)
    #expect(try refreshed { state, sections in state.move(1, sections) } == .service("codex"))
    guard case .account(let account) = try refreshed({ state, sections in for _ in 0..<3 { state.move(1, sections) } }) else { Issue.record("The row did not refresh."); return }
    #expect(account.pin == "codex/2")
    #expect(try refreshed({ state, sections in state.move(1, sections) }, isRepeat: true) == nil)
}

@Test @MainActor func commandDeleteDoesNothingOnAHeading() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])])
    defer { page.close() }
    page.state.move(1, page.store.reply!.sections())
    #expect(page.state.selection == "section codex")
    try page.commandDelete()
    #expect(page.store.hidden.isEmpty && page.state.selection == "section codex")
}

@Test @MainActor func aClickOnTheHeadingButtonRefreshesTheService() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])])
    defer { page.close() }
    #expect(try page.row("Refresh Codex").isEnabled)
    try page.press("Refresh Codex")
    #expect(page.store.refreshing == .service("codex") && page.state.folded.isEmpty)
    #expect(try !page.row("Refresh Codex").isEnabled && !page.store.canRefresh(.all))
}

@Test @MainActor func withNoRefreshKeyEachRefreshIsOffAndSaysWhy() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)])], refreshKey: false)
    defer { page.close() }
    let button = try page.row("Refresh Codex"), row = try page.row("Account 0, Has quota")
    #expect(!button.isEnabled && button.help.contains("Add a refresh key in Connection."))
    #expect(row.actions == ["Hide Account"] && row.help.contains("Add a refresh key in Connection."))
    #expect(!page.store.canRefresh(.all) && page.elements.contains { $0.text.contains("Refresh is off: add a refresh key in Connection.") })
    page.state.selection = "codex/1"
    try page.optionCommandR()
    #expect(page.store.refreshing == nil)
}

@Test @MainActor func anAccountWithNoUserIsRefreshedOnlyWithItsService() throws {
    let page = try QuotaPage([("codex/1", [("7 days", 70)]), (nil, [("7 days", 70)])])
    defer { page.close() }
    let row = try page.row("Account 1, Has quota")
    #expect(row.actions.isEmpty && row.help.contains("magpie cannot tell it from the others. Refresh the service."))
    page.state.selection = "codex"
    try page.optionCommandR()
    #expect(page.store.refreshing == nil && page.store.canRefresh(.service("codex")))
}

private let time = now.formatted(date: .omitted, time: .shortened)

@Test(arguments: [
    (RefreshTarget.all, "uuu", [], false, "Updated \(time)."),
    (.all, "uxa", [], false, "Updated \(time). Not updated: N1. Not asked: N2."),
    (.all, "ujx", ["It failed."], false, "It failed. Updated \(time). Not updated: N2."),
    (.all, "jjj", ["It failed."], false, "It failed."),
    (.all, "jjj", [], false, "Just updated. magpie reads again 30 seconds after the last refresh."),
    (.service("codex"), "jj", [], true, "Codex: Just updated. magpie reads again one minute after the last read."),
    (.service("codex"), "jx", [], false, "Codex: Not updated: N1."),
    (.all, "uxxxxx", [], false, "Updated \(time). Not updated: N1, N2, N3 and 1 more, 1 hidden."),
    (.all, "xxx", ["It failed."], false, "It failed. No account updated."),
    (.service("codex"), "xa", [], false, "Codex: Not updated: N0. Not asked: N1."),
    (.all, "uuuuuxx", [], false, "Updated \(time). Not updated: 2 hidden."),
    (.all, "uuuuaaa", [], false, "Updated \(time). Not asked: N4, 2 hidden."),
    (.all, "", ["It failed."], false, "It failed."),
] as [(RefreshTarget, String, [String], Bool, String)])
func theLineSaysHowARefreshEnded(target: RefreshTarget, results: String, failures: [String], isPlain: Bool, line: String) throws {
    let items = results.indices.map { ["provider": "codex", "alias": "N\(results.distance(from: results.startIndex, to: $0))"] }
    let accounts = try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8)).accounts
    let kinds: [Character: QuotaResult] = ["u": .updated, "j": .justUpdated, "a": .notAsked, "x": .notUpdated]
    let outcome = QuotaOutcome(target: target, time: now, failures: failures, results: zip(accounts, results).map { QuotaRefreshed(account: $0, result: kinds[$1]!) }, isPlain: isPlain)
    #expect(outcome.line(service: "Codex") { ["N5", "N6"].contains($0.name) } == line)
}

@Test func theLineOfOneAccountNamesItUnlessItIsHidden() throws {
    let reply = try QuotaReply(quotas: Data(#"{"data":[{"provider":"codex","alias":"A"}]}"#.utf8), accounts: Data(#"{"data":[]}"#.utf8))
    let account = try #require(reply.accounts.first)
    let outcome = QuotaOutcome(target: .account(account), time: now, results: [QuotaRefreshed(account: account, result: .notUpdated)])
    #expect(outcome.line(service: nil) { _ in false } == "A: Not updated." && outcome.line(service: nil) { _ in true } == "Hidden account: Not updated.")
}

@Test func theFullLineNamesEachAccount() throws {
    let items = (0..<6).map { ["provider": "codex", "alias": "N\($0)"] }
    let accounts = try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8)).accounts
    let outcome = QuotaOutcome(target: .all, time: now, results: accounts.map { QuotaRefreshed(account: $0, result: $0.name == "N0" ? .updated : .notUpdated) })
    #expect(outcome.line(service: nil, isFull: true) { $0.name == "N5" } == "Updated \(time). Not updated: N1, N2, N3, N4, 1 hidden.")
}

@Test func theResultStaysOnlyWhileItIsTrue() throws {
    /// The age of each account; nil: magpie does not have it.
    func reply(_ a: Double?, _ b: Double?) throws -> QuotaReply {
        let items = [("A", a), ("B", b)].compactMap { name, age in age.map { ["provider": "codex", "alias": name, "readAt": now.addingTimeInterval(-$0).formatted(.iso8601)] } }
        return try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8))
    }
    let old = try reply(600, 600), new = try reply(-60, -60)
    func line(_ results: [QuotaResult], _ failures: [String] = [], then reply: QuotaReply, after seconds: Double) -> String? {
        QuotaOutcome(target: .all, time: now, failures: failures, results: zip(old.accounts, results).map { QuotaRefreshed(account: $0, result: $1) })
            .current(reply, now: now + seconds)?.line(service: nil) { _ in false }
    }
    #expect(line([.updated, .updated], then: old, after: 59) == "Updated \(time)." && line([.updated, .updated], then: old, after: 61) == nil)
    #expect(line([], ["It failed."], then: old, after: 59) == "It failed." && line([], ["It failed."], then: old, after: 61) == nil)
    #expect(line([.updated, .notUpdated], ["It failed."], then: old, after: 61) == "Updated \(time). Not updated: B.")
    #expect(line([.updated, .justUpdated], ["It failed."], then: old, after: 61) == nil)
    #expect(line([.notUpdated, .notUpdated], then: old, after: 900) == "No account updated.")
    #expect(try line([.notUpdated, .notAsked], then: reply(-60, 600), after: 1) == "Not asked: B.")
    #expect(try line([.notUpdated, .notUpdated], then: reply(nil, 600), after: 1) == "Not updated: B.")
    #expect(line([.notUpdated, .notAsked], then: new, after: 1) == nil)
    for result in [QuotaResult.notUpdated, .notAsked] {
        let outcome = QuotaOutcome(target: .all, time: now, results: old.accounts.map { QuotaRefreshed(account: $0, result: result) })
        #expect(outcome.mark(old.accounts[0]) == result && outcome.mark(new.accounts[0]) == nil)
    }
}
