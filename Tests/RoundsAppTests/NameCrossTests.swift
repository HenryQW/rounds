import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing

/// The cross of each name (SET-5).
@MainActor extension Hosted {
    fileprivate convenience init(authors: [String]) throws {
        Element.turnOn()
        try self.init(.autoApprove) { $0.approve.authors = authors }
    }

    fileprivate func crosses(_ label: String = "Authors") throws -> [NSButton] {
        try field(label).subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
    }

    @discardableResult fileprivate func press(_ name: String, nth: Int = 0, in label: String = "Authors") throws -> NSPoint {
        try field(label).scrollToVisible(field(label).bounds)
        settle()
        let named = try crosses(label).filter { $0.toolTip == "Remove \(name)" }
        try #require(named.count > nth, "\(name)")
        let cross = named[nth], point = cross.convert(NSPoint(x: cross.bounds.midX, y: cross.bounds.midY), to: nil)
        #expect(hit(point) === cross)
        try click(point)
        return point
    }

    fileprivate func hit(_ point: NSPoint) -> NSView? {
        let content = window.contentView!
        return content.hitTest(content.superview!.convert(point, from: nil))
    }

    fileprivate func click(_ point: NSPoint, count: Int = 1) throws {
        asEvent { [window] in
            // A window that is not ordered in gets no mouse events.
            let hadFocus = window.firstResponder !== window
            window.alphaValue = 0
            window.orderFrontRegardless()
            // The first time, the window gives the focus to a field.
            if !hadFocus { window.makeFirstResponder(nil) }
        }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
        }
        let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
        asEvent { [window] in
            window.postEvent(up, atStart: false)
            window.sendEvent(down)
            window.discardEvents(matching: .leftMouseUp, before: nil)
            window.orderOut(nil)
        }
    }

    /// AppKit stops the run loop that it posts an event from. From the one of the test run, that ends the run with no error.
    private func asEvent(_ work: @escaping @MainActor () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated(work) }
        settle()
    }

    /// A point in the second half of a token gives the index after it.
    fileprivate func characterAfter(_ cross: NSButton, _ editor: NSTextView) -> Int {
        editor.characterIndexForInsertion(at: editor.convert(NSPoint(x: cross.bounds.midX, y: cross.bounds.midY), from: cross))
    }

    fileprivate func expect(_ names: [String], typed: String? = nil, at place: SourceLocation = #_sourceLocation) throws {
        #expect(saved.approve.authors == names, sourceLocation: place)
        #expect(try shows("Authors") == names + (typed.map { ["text:\($0)"] } ?? []), sourceLocation: place)
        #expect(try crosses().map(\.toolTip) == names.map { "Remove \($0)" }, sourceLocation: place)
    }
}

private let here = NSRange(location: NSNotFound, length: 0)

@MainActor @Test func aCrossRemovesItsNameAndGivesNoFocus() throws {
    let page = try Hosted(authors: ["ana", "ben", "cleo"])
    defer { page.close() }
    try page.press("ben")
    try page.expect(["ana", "cleo"])
    #expect(try page.field("Authors").currentEditor() == nil)
}

@MainActor @Test(arguments: [(2, 0, 1, 0), (3, 0, 2, 0), (1, 3, 1, 2)])
func aCrossKeepsTheCaretAndTheTypedText(_ start: Int, _ length: Int, _ newStart: Int, _ newLength: Int) throws {
    let page = try Hosted(authors: ["ana", "ben", "cleo", "dev"])
    defer { page.close() }
    try page.type("zo", in: "Authors")
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange(location: start, length: length))
    page.settle()
    try page.press("ben")
    try page.expect(["ana", "cleo", "dev"], typed: "zo")
    #expect(try page.field("Authors").currentEditor() === editor && editor.selectedRange() == NSRange(location: newStart, length: newLength))
    page.undo()
    try page.expect(["ana", "ben", "cleo", "dev"], typed: "zo")
}

@MainActor @Test func aCrossKeepsTheTextOfAnInputMethod() throws {
    let page = try Hosted(authors: ["ana", "ben"])
    defer { page.close() }
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange())
    editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: here)
    page.settle()
    #expect(editor.hasMarkedText())
    #expect(try page.crosses().map { page.characterAfter($0, editor) } == [3, 4])
    try page.press("ana")
    #expect(!editor.hasMarkedText())
    try page.expect(["ben"], typed: "ni")
    page.undo()
    try page.expect(["ana", "ben"], typed: "ni")
}

@MainActor @Test(arguments: [0, 1]) func aCrossRemovesOneOfTwoEqualNames(_ nth: Int) throws {
    let page = try Hosted(authors: [])
    defer { page.close() }
    page.model.defaults.set(["approve": ["authors": ["ana", "ben", "ana"]]], forKey: "houseRules")
    page.model.load()
    page.settle()
    try page.press("ana", nth: nth)
    try page.expect(nth == 0 ? ["ben", "ana"] : ["ana", "ben"])
}

@MainActor @Test func aCrossFromBeforeAChangeFromOutsideRemovesNoOtherName() throws {
    let page = try Hosted(authors: ["ana", "ben", "cleo"])
    defer { page.close() }
    let old = try page.crosses()[1]
    page.storeFields { $0.approve.authors = ["ana", "cleo"] }
    page.model.load()
    page.settle()
    old.performClick(nil)
    page.settle()
    try page.expect(["ana", "cleo"])
}

@MainActor @Test func aDoubleClickRemovesOneName() throws {
    let page = try Hosted(authors: ["aaa", "aab", "aac"])
    defer { page.close() }
    let point = try page.press("aaa")
    #expect((page.hit(point) as? NSButton)?.toolTip == "Remove aab")
    try page.click(point, count: 2)
    try page.expect(["aab", "aac"])
}

@MainActor @Test(arguments: [640.0, 460]) func eachCrossIsAtTheEndOfItsName(_ width: Double) throws {
    let long = "a-name-" + String(repeating: "that-is-long-", count: 12)
    let names = ["ana", "ben-ito", "cleo-morgan", "dev-omar", "eli-stone", "fay-wu", "gus-gray", long, "hana-lee", "ivy"]
    let page = try Hosted(authors: [])
    defer { page.close() }
    page.model.defaults.set(["approve": ["authors": names]], forKey: "houseRules")
    page.model.load()
    page.window.setContentSize(NSSize(width: width, height: 480))
    try page.type("typed words", in: "Authors")
    page.window.makeFirstResponder(nil)
    page.settle()
    let field = try page.field("Authors"), height = field.frame.height
    func places() throws -> [NSRect] {
        let crosses = try page.crosses(), frames = crosses.map(\.frame)
        #expect(crosses.map(\.toolTip) == names.map { "Remove \($0)" })
        for (i, frame) in frames.enumerated() {
            #expect(field.bounds.contains(frame))
            #expect(!frames[(i + 1)...].contains { $0.intersects(frame) })
        }
        return frames
    }
    let atRest = try places()
    let editor = try page.edit("Authors")
    page.settle()
    let inEditing = try places()
    #expect(field.frame.height == height)
    #expect(try page.crosses().map { page.characterAfter($0, editor) } == Array(1...names.count))
    for (i, frame) in inEditing.enumerated() {
        // The editor and the field do not cut a long name at the same letter.
        #expect(abs(atRest[i].minX - frame.minX) < (names[i] == long ? 12 : 1) && abs(atRest[i].minY - frame.minY) < 1 && abs(atRest[i].midY - frame.midY) < 1, "\(names[i])")
    }
}

/// Two lines of names have the space of two names side by side between them, at rest and while the field edits.
@MainActor @Test func theLinesOfNamesAreAsFarApartAsTheNames() throws {
    let names = ["ana", "ben-ito", "cleo-morgan", "dev-omar", "eli-stone", "fay-wu", "gus-gray", "hana-lee", "ivy", "jo-park", "kim-ray", "lou-fox"]
    let page = try Hosted(authors: names)
    defer { page.close() }
    page.window.appearance = NSAppearance(named: .aqua)
    page.settle()
    let field = try page.field("Authors")
    func check(_ state: String) throws {
        let image = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
        field.cacheDisplay(in: field.bounds, to: image)
        let scale = Double(image.pixelsWide) / field.bounds.width
        func isToken(_ x: Int, _ y: Int) -> Bool { (image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).map { $0.alphaComponent > 0.5 && $0.blueComponent - $0.redComponent > 0.08 } ?? false }
        func runs(_ line: [Bool]) -> [(isToken: Bool, length: Double)] {
            line.reduce(into: []) { if $0.last?.isToken == $1 { $0[$0.count - 1].length += 1 / scale } else { $0.append(($1, 1 / scale)) } }
        }
        // The empty start of the first name of each line, and the edge over the letters of the first line.
        let down = runs((0..<image.pixelsHigh).map { isToken(Int(12 * scale), $0) }), top = try #require(down.first).length
        let across = runs((0..<image.pixelsWide).map { isToken($0, Int((top + 1.5) * scale)) })
        try #require(down.count >= 5 && across.count >= 5, "\(state): \(down) \(across)")
        #expect(abs(down[0].length - down[down.count - 1].length) < 0.6, "\(state): \(down)")
        for gap in down.dropFirst().dropLast() where !gap.isToken { #expect(abs(gap.length - across[2].length) < 0.6, "\(state): \(gap.length), \(across[2].length)") }
    }
    try check("at rest")
    let editor = try page.edit("Authors")
    page.settle()
    try check("editing")
    // The editor makes its text new in each of these steps.
    try page.type("mia", in: "Authors")
    try check("typed text")
    editor.setSelectedRange(NSRange(location: 2, length: 6))
    try page.key(#selector(NSResponder.deleteBackward(_:)))
    try page.expect(Array(names[..<2] + names[8...]), typed: "mia")
    // The typed text goes first (D78).
    page.undo()
    page.undo()
    try page.expect(names)
    try check("undo of two lines")
}

@MainActor @Test func eachCrossIsAButtonAndAnActionOfTheField() throws {
    let page = try Hosted(authors: ["ana", "ben", "cleo"])
    defer { page.close() }
    func actions() throws -> [NSAccessibilityCustomAction] {
        try (page.field("Authors").cell?.accessibilityCustomActions() ?? []).filter { $0.name.hasPrefix("Remove ") }
    }
    let labels = ["Remove ana", "Remove ben", "Remove cleo"]
    func buttons() -> [Element] { page.elements.filter { $0.isButton && labels.contains($0.label) } }
    #expect(buttons().map(\.label) == labels)
    #expect(try actions().map(\.name) == labels)
    try #require(buttons().first { $0.label == "Remove ben" }).press()
    page.settle()
    try page.expect(["ana", "cleo"])
    let handler = try #require(actions().first { $0.name == "Remove ana" }?.handler)
    #expect(handler())
    page.settle()
    try page.expect(["cleo"])
    for isOff in [false, true] {
        page.show(SettingsView(model: page.model, workflow: page.workflow, content: .page(.autoApprove)).disabled(isOff))
        #expect(try page.crosses().isEmpty == isOff)
    }
    #expect(try buttons().isEmpty && actions().isEmpty)
    #expect(try page.shows("Authors") == ["cleo"])
}

@MainActor @Test func aCrossOnABaseRemovesItsLabelAndOneUndoBringsBackBoth() throws {
    Element.turnOn()
    let all = [MergeBranch(base: "dev", label: ""), MergeBranch(base: "release", label: "ship-it")]
    let page = try Hosted(.autoMerge) {
        $0.merge.enabled = true
        $0.merge.branches = all
    }
    defer { page.close() }
    try page.press("release", in: "Base branches")
    #expect(page.saved.merge.branches == [all[0]])
    #expect(page.texts.contains("You removed release and its label ship-it. Command-Z brings back both."))
    page.undo()
    #expect(try page.saved.merge.branches == all && page.shows("Base branches") == ["dev", "release"])
}
