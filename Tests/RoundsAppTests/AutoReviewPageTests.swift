import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import TestDefaults
import Testing

@MainActor private final class KeyWindow: NSWindow {
    // A test run is not the active app, so its window never gets the keyboard focus.
    var isKey = true
    override var isKeyWindow: Bool { isKey }
    // A sheet orders its window to the front, so the window is outside the screen.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// The real page in a window that never shows, with the settings in memory.
@MainActor final class Hosted {
    let model: SettingsModel
    let workflow: WorkflowModel
    let window: NSWindow
    private let host: NSHostingView<AnyView>
    private let folder: URL

    init(_ change: (inout ApproveSettings) -> Void) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = SettingsModel(defaults: MemoryDefaults(), importing: folder.appending(path: "config.json"))
        workflow = WorkflowModel(store: SharedStore(path: folder.appending(path: "auto-git.sqlite")))
        window = KeyWindow(contentRect: NSRect(x: -20_000, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(EmptyView()))
        store(change)
        window.contentView = host
        show(.autoApprove)
    }

    func show(_ page: AutoGitSettingsPage) { show(SettingsView(model: model, workflow: workflow, content: .page(page))) }

    func show(_ view: some View) {
        host.rootView = AnyView(view)
        settle()
    }

    /// Writes the settings as another program does.
    func store(_ change: (inout ApproveSettings) -> Void) {
        var c = saved
        change(&c.approve)
        try! ConfigDocument.load(from: model.defaults, importing: model.importURL).save(c, to: model.defaults)
    }

    var saved: ConfigFields { (try? ConfigDocument.load(from: model.defaults, importing: model.importURL).fields) ?? ConfigFields() }

    func close() {
        window.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func settle(_ seconds: Double = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.layoutSubtreeIfNeeded()
    }

    var elements: [Element] { Element(object: host).all }
    var texts: [String] { elements.flatMap { [$0.label, $0.text] } }

    func toggle(_ label: String) throws {
        let frame = try #require(elements.first { $0.label == label }, "\(label)").frame
        let control = try #require(views.first { $0 is NSSwitch && window.convertToScreen($0.convert($0.bounds, to: nil)).intersects(frame) })
        (control as! NSSwitch).performClick(nil)
        settle()
    }

    var fields: [NSTextField] {
        views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }

    var views: [NSView] {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        return all(host)
    }

    func field(_ label: String) throws -> NSTokenField { try #require(fields.compactMap { $0 as? NSTokenField }.first { $0.cell?.accessibilityLabel() == label }) }

    func shows(_ label: String) throws -> [String] {
        try (field(label).objectValue as? [Any] ?? []).map { ($0 as? String).map { "text:\($0)" } ?? ($0 as! NSObject).value(forKey: "name") as! String }
    }

    @discardableResult func edit(_ label: String) throws -> NSTextView {
        let field = try field(label)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        return editor
    }

    func type(_ text: String, in label: String) throws {
        let editor = try edit(label)
        for c in text { editor.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        settle()
    }

    func key(_ command: Selector) throws {
        try #require(window.firstResponder as? NSTextView).doCommand(by: command)
        settle()
    }

    func undo(redo: Bool = false) {
        _ = window.firstResponder?.tryToPerform(Selector((redo ? "redo:" : "undo:")), with: nil)
        settle()
    }
}

private let newline = #selector(NSResponder.insertNewline(_:)), delete = #selector(NSResponder.deleteBackward(_:))

@MainActor @Test(arguments: [("fay_wu", "\"fay_wu\" is not a valid GitHub login"), ("Ana", "\"Ana\" is already in the list.")])
func aNameThatIsRefusedStaysAsText(_ name: String, _ reason: String) throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    try page.type(name, in: "Authors")
    try page.key(newline)
    func check() throws {
        #expect(try page.shows("Authors") == ["ana", "ben", "text:\(name)"])
        #expect(page.model.authors.error?.hasPrefix(reason) == true)
        #expect(page.saved.approve.authors == ["ana", "ben"])
    }
    try check()
    #expect(try page.field("Authors").currentEditor() != nil)
    page.window.makeFirstResponder(nil)
    page.settle()
    try check()
    page.show(.autoMerge)
    page.show(.autoApprove)
    try check()
}

@MainActor @Test func returnAddsTheNameAndKeepsTheFocus() throws {
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    try page.edit("Authors")
    try page.key(newline)
    #expect(page.model.authors.error == nil && page.saved.approve.authors == ["ana"])
    try page.type("ben", in: "Authors")
    #expect(page.saved.approve.authors == ["ana"])
    try page.key(newline)
    #expect(page.saved.approve.authors == ["ana", "ben"])
    #expect(try page.shows("Authors") == ["ana", "ben"])
    try page.type("cleo", in: "Authors")
    try page.key(newline)
    #expect(page.saved.approve.authors == ["ana", "ben", "cleo"])
}

@MainActor @Test func oneUndoBringsBackTheNameAndTheSavedValue() throws {
    let page = try Hosted { $0.authors = ["ana", "ben", "cleo"] }
    defer { page.close() }
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange(location: 1, length: 1))
    try page.key(delete)
    #expect(page.saved.approve.authors == ["ana", "cleo"])
    #expect(try page.shows("Authors") == ["ana", "cleo"])
    page.undo()
    #expect(page.saved.approve.authors == ["ana", "ben", "cleo"])
    #expect(try page.shows("Authors") == ["ana", "ben", "cleo"])
    page.undo(redo: true)
    #expect(page.saved.approve.authors == ["ana", "cleo"])
    #expect(try page.shows("Authors") == ["ana", "cleo"])
}

@MainActor @Test func aPlainFieldKeepsItsUndo() throws {
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    try page.edit("Authors")
    page.window.makeFirstResponder(page.fields.first { !($0 is NSTokenField) })
    let editor = try #require(page.window.firstResponder as? NSTextView)
    #expect(editor.allowsUndo)
}

@MainActor @Test(arguments: ["a, b", "a b", "a\nb"]) func aPastedListMakesNoNameByItself(_ text: String) throws {
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    let editor = try page.edit("Authors")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString(text, forType: .string)
    #expect(editor.readSelection(from: board))
    page.settle()
    #expect(page.saved.approve.authors == ["ana"] && page.model.authors.input == text)
    try page.key(newline)
    #expect(page.saved.approve.authors == ["ana"])
    #expect(page.model.authors.error?.contains("is not a valid GitHub login") == true && page.model.authors.input == text)
}

@MainActor @Test func aNameThatIsPastedOrDraggedIsText() throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    let editor = try page.edit("Authors"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    editor.setSelectedRange(NSRange(location: 0, length: 1))
    #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
    editor.setSelectedRange(NSRange(location: 2, length: 0))
    #expect(editor.readSelection(from: board))
    page.settle()
    #expect(try page.shows("Authors") == ["ana", "ben", "text:ana"])
    #expect(page.saved.approve.authors == ["ana", "ben"])
}

@MainActor @Test func aChangeFromOutsideOrAnUndoShowsWhileTheFieldEdits() throws {
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    try page.type("cl", in: "Authors")
    page.model.change(\.approve.authors, ["ana", "ben"])
    page.settle()
    #expect(try page.shows("Authors") == ["ana", "ben", "text:cl"])
    page.undo()
    #expect(try page.shows("Authors") == ["ana", "text:cl"])
    page.store { $0.authors = ["dev", "eli"] }
    page.model.load()
    page.settle()
    #expect(try page.shows("Authors") == ["dev", "eli", "text:cl"])
    #expect(page.saved.approve.authors == ["dev", "eli"])
    try page.type("eo", in: "Authors")
    try page.key(newline)
    #expect(page.saved.approve.authors == ["dev", "eli", "cleo"])
}

@MainActor @Test func aStalePageKeepsTheNameAddedOutside() throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    page.store { $0.authors.append("zoe") }
    try page.edit("Authors")
    try page.key(delete)
    #expect(page.saved.approve.authors == ["ana", "zoe"])
    #expect(try page.shows("Authors") == ["ana", "zoe"])
    page.store { $0.authors.append("yan") }
    try page.type("cleo", in: "Authors")
    try page.key(newline)
    #expect(page.saved.approve.authors == ["ana", "zoe", "yan", "cleo"])
    #expect(try page.shows("Authors") == ["ana", "zoe", "yan", "cleo"])
}

@MainActor @Test func aChangeFromOutsideWaitsForMarkedText() throws {
    let page = try Hosted { $0.skipKeywords = ["wip"] }
    defer { page.close() }
    let editor = try page.edit("Keyword")
    editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: here)
    page.store { $0.skipKeywords = ["wip", "hold"] }
    page.model.load()
    page.settle()
    #expect(editor.hasMarkedText())
    editor.insertText("你", replacementRange: here)
    page.settle()
    #expect(try page.shows("Keyword") == ["wip", "hold", "text:你"])
    try page.key(newline)
    #expect(page.saved.approve.skipKeywords == ["wip", "hold", "你"])
}

private let here = NSRange(location: NSNotFound, length: 0)

@MainActor @Test func aCommandThatDoesNotDeleteANameKeepsTheList() throws {
    let page = try Hosted { $0.owners = ["acme", "globex"] }
    defer { page.close() }
    let commands = ["deleteToBeginningOfLine:", "deleteToEndOfLine:", "deleteToBeginningOfParagraph:", "deleteToEndOfParagraph:", "deleteWordBackward:",
                    "deleteWordForward:", "deleteToMark:", "deleteBackwardByDecomposingPreviousCharacter:", "transpose:", "yank:", "uppercaseWord:",
                    "capitalizeWord:", "insertTabIgnoringFieldEditor:", "cancelOperation:"]
    for command in commands {
        for range in [NSRange(location: 5, length: 0), NSRange(location: 1, length: 0), NSRange(location: 0, length: 5)] {
            try page.edit("Owners")
            page.model.owners.input = "big"
            page.settle(0.03)
            try page.edit("Owners").setSelectedRange(range)
            try #require(page.window.firstResponder as? NSTextView).doCommand(by: Selector((command)))
            page.settle(0.03)
            #expect(page.saved.approve.owners == ["acme", "globex"], "\(command) \(range)")
            #expect(try page.shows("Owners").prefix(2) == ["acme", "globex"], "\(command) \(range)")
        }
    }
}

@MainActor @Test func commandDeleteDeletesOnlyTheTypedText() throws {
    let page = try Hosted { $0.owners = ["acme"] }
    defer { page.close() }
    try page.type("big", in: "Owners")
    try page.key(#selector(NSResponder.deleteToBeginningOfLine(_:)))
    #expect(try page.saved.approve.owners == ["acme"] && page.shows("Owners") == ["acme"])
}

private final class DragBoard: NSPasteboard {
    override var name: NSPasteboard.Name { .drag }
}

/// The steps of AppKit for a drag in one field, with no drag and not on the pasteboard of the system.
@MainActor @Test func aNameDraggedInItsFieldStaysWhereItIs() throws {
    let page = try Hosted { $0.owners = ["acme"] }
    defer { page.close() }
    try page.type("big", in: "Owners")
    let editor = try page.edit("Owners"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    object_setClass(board, DragBoard.self)
    editor.setSelectedRange(NSRange(location: 0, length: 2))
    #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
    editor.setSelectedRange(NSRange(location: 4, length: 0))
    _ = editor.readSelection(from: board)
    let source = NSRange(location: 0, length: 2)
    #expect(editor.shouldChangeText(in: source, replacementString: ""))
    editor.textStorage?.replaceCharacters(in: source, with: "")
    editor.didChangeText()
    page.settle()
    #expect(try page.saved.approve.owners == ["acme"] && page.shows("Owners") == ["acme", "text:big"])
}

@MainActor @Test func theFirstUndoTakesBackTheTypedText() throws {
    let page = try Hosted { _ in }
    defer { page.close() }
    try page.type("acme", in: "Owners")
    try page.key(newline)
    try page.type("glo", in: "Owners")
    page.undo()
    #expect(try page.saved.approve.owners == ["acme"] && page.shows("Owners") == ["acme"])
    page.undo()
    #expect(try page.saved.approve.owners.isEmpty && page.shows("Owners").isEmpty)
}

@MainActor @Test func aCancelledInputMethodKeepsTheName() throws {
    let page = try Hosted { $0.owners = ["acme"] }
    defer { page.close() }
    let editor = try page.edit("Owners")
    editor.setSelectedRange(NSRange(location: 0, length: 1))
    editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: here)
    page.settle()
    editor.setMarkedText("", selectedRange: NSRange(), replacementRange: here)
    page.settle()
    #expect(try page.shows("Owners") == ["acme"])
    try page.type("a", in: "Owners")
    #expect(try page.saved.approve.owners == ["acme"] && page.shows("Owners") == ["acme", "text:a"])
}

@MainActor @Test func aSelectedNameStaysSelectedAfterAChangeFromOutside() throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange(location: 1, length: 1))
    page.store { $0.authors = ["ana", "ben", "out"] }
    page.model.load()
    page.settle()
    try page.key(delete)
    #expect(page.saved.approve.authors == ["ana", "out"])
    editor.setSelectedRange(NSRange(location: 0, length: 1))
    page.store { $0.authors = ["out", "cleo"] }
    page.model.load()
    page.settle()
    try page.key(delete)
    #expect(page.saved.approve.authors == ["out", "cleo"])
}

@MainActor @Test func aLetterOverEachNameKeepsTheList() throws {
    let page = try Hosted { $0.owners = ["acme", "globex"] }
    defer { page.close() }
    try page.edit("Owners").selectAll(nil)
    try #require(page.window.firstResponder as? NSTextView).insertText("z", replacementRange: here)
    page.settle()
    #expect(try page.saved.approve.owners == ["acme", "globex"] && page.shows("Owners") == ["acme", "globex", "text:z"])
}

@MainActor @Test func textOnTheTwoSidesOfANameIsNotOneWord() throws {
    let page = try Hosted { $0.owners = ["acme"] }
    defer { page.close() }
    try page.type("corp", in: "Owners")
    let editor = try page.edit("Owners")
    editor.setSelectedRange(NSRange())
    editor.insertText("big", replacementRange: here)
    page.settle()
    try page.key(newline)
    #expect(try page.saved.approve.owners == ["acme"] && page.shows("Owners") == ["acme", "text:big corp"])
}

@MainActor @Test func cutRemovesTheSelectedNames() throws {
    let page = try Hosted { $0.authors = ["ana", "ben", "cleo"] }
    defer { page.close() }
    try page.type("zo", in: "Authors")
    let editor = try page.edit("Authors"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func copy() {
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
    }
    // Cut is a copy and a delete in one event. A copy alone leaves nothing behind for a later edit.
    copy()
    page.settle()
    editor.delete(nil)
    page.settle()
    #expect(page.saved.approve.authors == ["ana", "ben", "cleo"])
    copy()
    editor.delete(nil)
    page.settle()
    #expect(try page.saved.approve.authors == ["ana", "cleo"] && page.shows("Authors") == ["ana", "cleo", "text:zo"])
    #expect(board.string(forType: .string) == "ben")
    page.undo()
    #expect(try page.saved.approve.authors == ["ana", "cleo"] && page.shows("Authors") == ["ana", "cleo"])
    page.undo()
    #expect(page.saved.approve.authors == ["ana", "ben", "cleo"])
}

@MainActor @Test(arguments: [false, true]) func oneUndoBringsBackANameThatWentWithTheTypedText(byCut: Bool) throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    try page.type("zo", in: "Authors")
    let editor = try page.edit("Authors"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    editor.setSelectedRange(NSRange(location: 1, length: 3))
    page.settle()
    if byCut {
        #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
        editor.delete(nil)
        page.settle()
    } else {
        try page.key(delete)
    }
    #expect(try page.saved.approve.authors == ["ana"] && page.shows("Authors") == ["ana"])
    page.undo()
    #expect(try page.saved.approve.authors == ["ana", "ben"] && page.shows("Authors") == ["ana", "ben"])
}

@MainActor @Test(arguments: ["deleteToBeginningOfLine:", "deleteWordBackward:", "insertText", "input method"])
func aRefusedDeleteLeavesTheSelectionWhereItWas(_ edit: String) throws {
    let page = try Hosted { $0.authors = ["ana", "ben", "cleo"] }
    defer { page.close() }
    let editor = try page.edit("Authors")
    let range = edit == "deleteWordBackward:" ? NSRange(location: 2, length: 0) : NSRange(location: 1, length: 1)
    editor.setSelectedRange(range)
    page.settle()
    switch edit {
    case "insertText": editor.insertText("", replacementRange: here)
    case "input method":
        editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: here)
        page.settle()
        editor.setMarkedText("", selectedRange: NSRange(), replacementRange: here)
    default: editor.doCommand(by: Selector((edit)))
    }
    page.settle()
    #expect(try page.saved.approve.authors == ["ana", "ben", "cleo"] && page.shows("Authors") == ["ana", "ben", "cleo"])
    #expect(editor.selectedRange() == range)
    try page.key(delete)
    #expect(try page.saved.approve.authors == ["ana", "cleo"] && page.shows("Authors") == ["ana", "cleo"])
}

@MainActor @Test func aWordTypedOverASelectedNameIsText() throws {
    let page = try Hosted { $0.owners = ["acme", "globex"] }
    defer { page.close() }
    let editor = try page.edit("Owners")
    editor.setSelectedRange(NSRange(location: 0, length: 1))
    page.settle()
    for c in "word" {
        editor.insertText(String(c), replacementRange: here)
        page.settle(0.03)
    }
    #expect(try page.saved.approve.owners == ["acme", "globex"] && page.shows("Owners") == ["acme", "globex", "text:word"])
}

@MainActor @Test func forwardDeleteRemovesTheNameAfterTheCaret() throws {
    let page = try Hosted { $0.authors = ["ana", "ben"] }
    defer { page.close() }
    try page.type("zo", in: "Authors")
    let forward = #selector(NSResponder.deleteForward(_:))
    try page.key(forward)
    #expect(try page.shows("Authors") == ["ana", "ben", "text:zo"])
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange(location: 2, length: 0))
    try page.key(forward)
    #expect(try page.shows("Authors") == ["ana", "ben", "text:o"])
    editor.setSelectedRange(NSRange(location: 1, length: 0))
    try page.key(forward)
    #expect(try page.saved.approve.authors == ["ana"] && page.shows("Authors") == ["ana", "text:o"])
}

@MainActor @Test(arguments: [true, false]) func deleteOfTheEditMenuRemovesTheSelectedNameInTheKeyWindow(isKey: Bool) throws {
    let page = try Hosted { $0.authors = ["ana", "ben", "cleo"] }
    defer { page.close() }
    let editor = try page.edit("Authors"), menu = NSMenu()
    menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "").target = editor
    editor.setSelectedRange(NSRange(location: 1, length: 1))
    page.settle()
    (page.window as! KeyWindow).isKey = isKey
    menu.performActionForItem(at: 0)
    page.settle()
    let left = isKey ? ["ana", "cleo"] : ["ana", "ben", "cleo"]
    #expect(try page.saved.approve.authors == left && page.shows("Authors") == left)
}

@MainActor @Test func cutOfOneOfTwoEqualNamesRemovesTheTwo() throws {
    let page = try Hosted { _ in }
    defer { page.close() }
    page.model.defaults.set(["approve": ["authors": ["ana", "ana", "ben"]]], forKey: "houseRules")
    page.model.load()
    page.settle()
    #expect(try page.shows("Authors") == ["ana", "ana", "ben"])
    let editor = try page.edit("Authors"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    editor.setSelectedRange(NSRange(location: 1, length: 1))
    page.settle()
    #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
    editor.delete(nil)
    page.settle()
    #expect(try page.saved.approve.authors == ["ben"] && page.shows("Authors") == ["ben"])
}

@MainActor @Test func refusedTextInAnEmptyListStaysAfterAPageChange() throws {
    let page = try Hosted { _ in }
    defer { page.close() }
    try page.type("bad_name", in: "Owners")
    try page.key(newline)
    page.show(.autoMerge)
    page.show(.autoApprove)
    #expect(try page.shows("Owners") == ["text:bad_name"])
    #expect(page.model.owners.error != nil && page.saved.approve.owners.isEmpty)
}

/// Settings written by another program can hold such entries (SET-5).
@MainActor @Test func aStoredNameThatIsNotValidShowsAndCanBeRemoved() throws {
    let page = try Hosted { _ in }
    defer { page.close() }
    page.model.defaults.set(["approve": ["authors": ["ana", "bad_name", "ben", "also bad"]]], forKey: "houseRules")
    page.model.load()
    page.settle()
    #expect(try page.shows("Authors") == ["ana", "bad_name", "ben", "also bad"])
    let editor = try page.edit("Authors")
    editor.setSelectedRange(NSRange(location: 2, length: 1))
    try page.key(delete)
    #expect(page.saved.approve.authors == ["ana", "bad_name", "also bad"])
    editor.setSelectedRange(NSRange(location: 1, length: 1))
    try page.key(delete)
    #expect(page.saved.approve.authors == ["ana", "also bad"])
    #expect(try page.shows("Authors") == ["ana", "also bad"])
}

@MainActor @Test func theHeightFollowsTheTextAndSettles() throws {
    let page = try Hosted { $0.authors = ["ana-park", "ben-ito", "cleo-m", "dev-omar", "eli-stone"] }
    defer { page.close() }
    let field = try page.field("Authors"), one = field.frame.height
    func settled() {
        page.settle()
        let height = field.frame.height
        for _ in 0..<5 {
            page.settle()
            #expect(field.frame.height == height)
        }
    }
    try page.type(String(repeating: "wide words ", count: 12), in: "Authors")
    settled()
    let wrapped = field.frame.height
    #expect(wrapped > one)
    page.window.setContentSize(NSSize(width: 320, height: 480))
    settled()
    #expect(field.frame.height > wrapped)
    page.window.setContentSize(NSSize(width: 640, height: 480))
    settled()
    #expect(field.frame.height == wrapped)
}

@MainActor @Test(arguments: [("Owners", "Empty: all. Repositories of every owner count, personal accounts too."), ("Repositories", "Empty: all. Every repository of the owners counts.")])
func theLastNameRemovedSaysThatAllCount(_ label: String, _ text: String) throws {
    Element.turnOn()
    let page = try Hosted { ($0.authors, $0.owners, $0.repos) = (["ana"], ["acme"], ["acme/api"]) }
    defer { page.close() }
    #expect(!page.texts.contains(text))
    try page.edit(label)
    try page.key(delete)
    #expect(page.texts.contains(text), "\(page.texts)")
    #expect(label == "Owners" ? page.saved.approve.owners.isEmpty : page.saved.approve.repos.isEmpty)
}

@MainActor @Test func eachControlSavesItsOwnSetting() throws {
    Element.turnOn()
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    var expected = page.saved
    func check(_ name: String, _ change: (inout ApproveSettings) -> Void) {
        change(&expected.approve)
        #expect(page.saved == expected, "\(name)")
    }
    func add(_ text: String, to label: String, _ change: (inout ApproveSettings) -> Void) throws {
        try page.type(text, in: label)
        try page.key(newline)
        check(label, change)
    }
    try add("ben", to: "Authors") { $0.authors = ["ana", "ben"] }
    try add("cleo", to: "On request") { $0.requestAuthors = ["cleo"] }
    try add("acme", to: "Owners") { $0.owners = ["acme"] }
    try add("acme/api", to: "Repositories") { $0.repos = ["acme/api"] }
    try add("main", to: "PR into branch") { $0.excludeBases = ["main"] }
    try add("wip", to: "Keyword") { $0.skipKeywords = ["wip"] }
    try page.toggle("Draft PR")
    check("Draft PR") { $0.skipDrafts.toggle() }
    try page.toggle("No checks")
    check("No checks") { $0.approveWithoutChecks.toggle() }
    try page.toggle("Green CI")
    check("Green CI") { $0.requireCIGreen.toggle() }
    try page.toggle("Review teammates' PRs")
    check("Review teammates' PRs") { $0.enabled.toggle() }
    page.window.makeFirstResponder(page.fields.first { !($0 is NSTokenField) })
    try #require(page.window.firstResponder as? NSTextView).insertText("Thanks", replacementRange: NSRange(location: NSNotFound, length: 0))
    try page.key(newline)
    check("Review body") { $0.reviewBody = "Thanks" }
}

@MainActor @Test func theActionPicksTheSettingsThatShow() throws {
    Element.turnOn()
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    let noBot = "Pick a bot. Until then, House Rules approves nothing and asks nobody."
    func shows(_ labels: String...) -> [Bool] { let texts = page.texts; return labels.map(texts.contains) }
    #expect(shows("Review body", "Edit Skip paths", "Edit Risk paths", noBot) == [true, true, false, false])
    page.workflow.setAsksBot(true, settings: page.model)
    page.settle()
    #expect(shows("Review body", "Edit Skip paths", "Edit Risk paths", noBot) == [false, false, true, true])
    page.workflow.setReviewer("bot:Checker", settings: page.model)
    page.settle()
    #expect(shows("Edit Risk paths", noBot) == [true, false])
}

/// The menu of the picker would open on the screen, so the test sets its binding and reads the title.
@MainActor @Test func thePickerOfTheActionSavesWhatItSays() throws {
    Element.turnOn()
    let page = try Hosted { $0.authors = ["ana"] }
    defer { page.close() }
    let picker = ReviewerAction(model: page.workflow, settings: page.model).asksBot
    for (asksBot, title, reviewer) in [(true, "Ask a Bot to Review It", ApproveSettings.noBot), (false, "Approve It", "")] {
        picker.wrappedValue = asksBot
        page.settle()
        #expect(page.saved.approve.reviewer == reviewer)
        #expect(page.elements.first { $0.role == "AXPopUpButton" && $0.label == "Action" }?.text == title)
    }
}

@MainActor @Test func anEmptyEventCommandSaysThatTheReviewsWait() throws {
    Element.turnOn()
    let page = try Hosted { ($0.authors, $0.reviewer) = (["ana"], "bot:Checker") }
    defer { page.close() }
    let warning = "The event command is empty, so each review waits."
    for command in [Orca.command, []] {
        try page.model.save { $0.events.command = command }
        page.settle()
        #expect(page.texts.contains(warning) == command.isEmpty)
    }
}

@MainActor @Test func tabGoesDownThePageAndEachControlHasItsName() throws {
    Element.turnOn()
    let page = try Hosted { ($0.authors, $0.owners) = (["ana"], ["acme"]) }
    defer { page.close() }
    let names = ["Authors", "On request", "Owners", "Repositories", "PR into branch", "Keyword", "Review body"]
    // The other controls take the focus only with Keyboard navigation of macOS on.
    try page.edit("Authors")
    var order: [CGFloat] = [], labels: [String] = []
    for _ in names {
        guard let field = (page.window.firstResponder as? NSTextView)?.delegate as? NSTextField else { break }
        order.append(field.convert(field.bounds, to: nil).maxY)
        labels.append(field.cell?.accessibilityLabel() ?? "")
        try page.key(#selector(NSResponder.insertTab(_:)))
        while let next = page.window.firstResponder, !(next is NSTextView), next !== page.window { page.window.selectNextKeyView(nil) }
    }
    #expect(order.count == names.count && order == order.sorted(by: >))
    #expect(Array(labels.dropLast()) == Array(names.dropLast()))
    let controls = page.elements.filter { ["AXTextField", "AXCheckBox", "AXPopUpButton"].contains($0.role) }
    #expect(controls.map(\.label) == ["Review teammates' PRs"] + names[..<4] + ["Draft PR"] + names[4..<6] + ["Green CI", "No checks", "Action", "Review body"])
    for outcome in AutoReviewRule(page.model.fields).steps.flatMap(\.outcomes) { #expect(page.texts.contains(outcome.phrase)) }
}

@MainActor @Test func theSheetOfThePathsSavesAndUndoes() throws {
    let page = try Hosted { ($0.authors, $0.skipPaths) = (["ana"], (1...25).map { "folder-\($0)/**" }) }
    defer { page.close() }
    // Only a window that is on has a sheet.
    page.window.alphaValue = 0
    page.window.orderFrontRegardless()
    defer { page.window.orderOut(nil) }
    page.model.editsPaths = true
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let sheet = try #require(page.window.attachedSheet)
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let field = try #require(all(sheet.contentView!).compactMap { $0 as? NSTextField }.first { $0.isEditable })
    func add(_ text: String) throws {
        sheet.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        page.settle()
        editor.doCommand(by: newline)
        page.settle()
    }
    func undo() {
        #expect(sheet.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
        page.settle()
    }
    try add("infra/**")
    #expect(page.saved.approve.skipPaths.count == 26)
    undo()
    #expect(page.saved.approve.skipPaths.count == 25)
    try add("folder-1/**")
    #expect(page.model.paths.error != nil && page.saved.approve.skipPaths.count == 25)
    #expect(sheet.frame.height <= 456, "\(sheet.frame.height)")
    try add("infra/**")
    page.model.editsPaths = false
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    #expect(page.window.attachedSheet == nil && page.saved.approve.skipPaths.count == 26)
    page.undo()
    #expect(page.saved.approve.skipPaths.count == 25)
}
