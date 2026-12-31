import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing

extension Hosted {
    fileprivate convenience init(_ change: (inout ApproveSettings) -> Void) throws { try self.init(.autoApprove) { change(&$0.approve) } }

    fileprivate func store(_ change: (inout ApproveSettings) -> Void) { storeFields { change(&$0.approve) } }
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
    #expect(editor.selectedRange() == NSRange(location: 2, length: 0))
    try page.key(#selector(NSResponder.deleteForward(_:)))
    #expect(page.saved.approve.authors == ["out", "cleo"])
}

@MainActor @Test func theCaretStaysWhereTheUserWas() throws {
    let page = try Hosted { $0.owners = ["acme"]; $0.authors = ["ana", "ben", "cleo", "dev"] }
    defer { page.close() }
    let forward = #selector(NSResponder.deleteForward(_:)), toStart = #selector(NSResponder.deleteToBeginningOfLine(_:))
    func caret(_ place: Int, _ step: String) { #expect((page.window.firstResponder as? NSTextView)?.selectedRange() == NSRange(location: place, length: 0), "\(step)") }

    // Forward Delete at the start removed the only owner, and an empty list counts all.
    try page.type("big", in: "Owners")
    try page.key(toStart)
    caret(1, "a refused edit in the typed text")
    try page.key(forward)
    try page.type("globex", in: "Owners")
    try page.key(newline)
    page.undo()
    caret(1, "an Undo of an add")
    try page.key(forward)
    #expect(page.saved.approve.owners == ["acme"])
    try page.key(delete)
    caret(0, "a delete of the only name")
    page.undo()
    caret(1, "an Undo of that delete")
    try page.type("big", in: "Owners")
    try page.edit("Owners").setSelectedRange(NSRange(location: 2, length: 0))
    try page.key(toStart)
    caret(1, "a refused edit in the middle of the typed text")
    #expect(try page.shows("Owners") == ["acme", "text:ig"])

    let editor = try page.edit("Authors"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    editor.setSelectedRange(NSRange(location: 2, length: 0))
    try page.key(delete)
    caret(1, "a delete")
    page.undo()
    caret(1, "an Undo of a delete")
    editor.setSelectedRange(NSRange(location: 2, length: 1))
    #expect(editor.writeSelection(to: board, types: editor.writablePasteboardTypes))
    editor.delete(nil)
    page.settle()
    #expect(page.saved.approve.authors == ["ana", "ben", "dev"])
    caret(2, "a Cut")
    editor.setSelectedRange(NSRange())
    editor.insertText("", replacementRange: NSRange(location: 1, length: 1))
    page.settle()
    #expect(try page.shows("Authors") == ["ana", "ben", "dev"])
    caret(0, "a refused edit with the caret at the start")

    // Only another program can write a name two times.
    var raw = try #require(page.model.defaults.object(forKey: ConfigDocument.defaultsKey) as? [String: Any])
    var approve = try #require(raw["approve"] as? [String: Any])
    approve["authors"] = ["ana", "ben", "ana"]
    raw["approve"] = approve
    page.model.defaults.set(raw, forKey: ConfigDocument.defaultsKey)
    page.model.load()
    page.settle()
    try page.edit("Authors")
    editor.doCommand(by: #selector(NSResponder.deleteWordBackward(_:)))
    page.settle()
    caret(3, "a refused edit after a name that is there two times")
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
    page.window.isKey = isKey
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
    let list = try #require(all(sheet.contentView!).compactMap { $0 as? NSTableView }.first)
    func shows(_ row: Int) -> Bool { list.visibleRect.insetBy(dx: 0, dy: -1).contains(list.rect(ofRow: row)) }
    #expect(!shows(24))
    try add("infra/**")
    #expect(page.saved.approve.skipPaths.count == 26)
    #expect(list.numberOfRows == 26 && shows(25), "an added path scrolls into view")
    undo()
    #expect(page.saved.approve.skipPaths.count == 25)
    try add("folder-1/**")
    #expect(page.model.paths.error != nil && page.saved.approve.skipPaths.count == 25)
    #expect(shows(0) && page.model.paths.selection == ["folder-1/**"])
    #expect(sheet.frame.height <= 456, "\(sheet.frame.height)")
    try add("infra/**")
    page.model.editsPaths = false
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    #expect(page.window.attachedSheet == nil && page.saved.approve.skipPaths.count == 26)
    page.undo()
    #expect(page.saved.approve.skipPaths.count == 25)
}

// MARK: The steps against the pass

private func reviewConfig(_ change: (inout ApproveSettings) -> Void = { _ in }) -> ConfigFields {
    var c = ConfigFields()
    c.approve.authors = ["octocat", "monalisa"]
    c.approve.requestAuthors = ["hubot", "monalisa"]
    c.approve.reviewer = "bot:Checker"
    c.events.command = Orca.command
    change(&c.approve)
    return c
}

private func everyRule(_ s: inout ApproveSettings) {
    (s.owners, s.repos, s.excludeBases, s.skipKeywords, s.skipPaths) = (["acme"], ["acme/api"], ["main"], ["WIP"], ["db/**"])
}

private let reviewConfigs = [
    reviewConfig(everyRule),
    reviewConfig { everyRule(&$0); $0.reviewer = "" },
    reviewConfig { everyRule(&$0); $0.excludeBases.append("release"); $0.skipKeywords.append("hold"); $0.owners.append("acme-labs") },
    reviewConfig { ($0.skipDrafts, $0.requireCIGreen) = (false, false) },
    reviewConfig { ($0.skipDrafts, $0.requireCIGreen, $0.reviewer) = (false, false, "") },
    reviewConfig { $0.approveWithoutChecks = true },
    reviewConfig { $0.authors = [] },
    reviewConfig { $0.requestAuthors = [] },
    reviewConfig { ($0.reviewer, $0.requestAuthors) = ("", []) },
    reviewConfig { ($0.reviewer, $0.skipPaths) = ("", ["!docs/**"]) },
    reviewConfig { $0.enabled = false },
    reviewConfig { ($0.authors, $0.requestAuthors) = ([], []) },
    reviewConfig { ($0.authors, $0.reviewer) = ([], "") },
    reviewConfig { $0.reviewer = ApproveSettings.noBot },
]

/// A teammate's PR that passes every rule, and what the record has about it.
private struct Theirs {
    enum Notice: CaseIterable { case none, sent, queued, failed }
    var byAuthors = true, author = "monalisa", repo = "acme/api", base = "dev", title = "Add a widget", body = "", draft = false
    var rollup: String? = "SUCCESS", files: [String]? = ["src/a.swift"], count = 1, request: ReviewRequest?, notice = Notice.none

    func plan(_ c: ConfigFields) -> [Pass.Action] {
        let url = URL(string: "https://github.com/\(repo)/pull/7")!
        let pr = ApproveCandidate(number: 7, url: url, repo: repo, author: author, isDraft: draft, base: base, headOid: "a1", rollupState: rollup,
                                  title: title, body: body, files: files, changedFiles: files == nil ? nil : count, byAuthors: byAuthors, request: request)
        var asked: [String: EventNotice] = [:]
        if notice != .none, case .queue(let payload, let state) = Events.review(pr, reviewer: "bot:Checker", reasons: [], requestedAt: request?.at, config: c, at: .distantPast) {
            asked[EventNotice.pr(repo: repo, number: 7)] = EventNotice(repo: repo, number: 7, state: state, payload: payload, tries: notice == .failed ? Events.maxTries : 0,
                                                                       at: .distantPast, sentAt: notice == .sent ? .distantPast : nil)
        }
        return Pass.plan(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [pr]), config: c, asked: asked)
    }
}

private func theirs(_ s: ApproveSettings) -> (passing: [Theirs], changes: [(inout Theirs) -> Void]) {
    let asked = ReviewRequest(at: Date(timeIntervalSince1970: 1_798_622_142))
    var passing = s.authors.isEmpty ? [] : [Theirs()]
    if s.readsRequests {
        passing.append(Theirs(byAuthors: false, request: asked))
        if !s.authors.isEmpty { passing.append(Theirs(request: ReviewRequest(at: asked.at, reviewedBefore: true))) }
    }
    let long = (1...100).map { "src/\($0).swift" }
    var changes: [(inout Theirs) -> Void] = [{ $0.author = "Me" }, { $0.repo = "acme/web" }, { $0.draft = true }, { $0.title = "wip" }, { $0.body = "On HOLD" }, { $0.body = "WIP" }]
    changes += ["main", "release"].map { v in { $0.base = v } }
    changes += [nil, "PENDING", "FAILURE"].map { v in { $0.rollup = v } }
    changes += [{ ($0.files, $0.count) = (["db/1.sql"], 1) }, { $0.files = nil }, { ($0.files, $0.count) = (long, 101) }]
    changes += [{ $0.request?.approvedByUser = true }, { $0.request?.enoughApprovals = true }, { $0.request?.changesAskedByUser = true },
                { $0.request?.reviewInProgress = true }, { $0.request?.at = nil }]
    changes += Theirs.Notice.allCases.map { v in { $0.notice = v } }
    return (passing, changes)
}

private let onRequestOnly = ["you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress", "request time not known"]

private func shown(_ reason: String, _ s: ApproveSettings) -> (step: AutoReviewRule.Step, words: String)? {
    let reason = reason.hasPrefix("review requested; ") ? String(reason.dropFirst(18)) : reason
    return switch reason {
    case "your own PR", "draft", "you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress",
         "request time not known": (.skip, reason)
    case "repository not in the list": (.place, reason)
    case let r where r.hasPrefix("base ") && r.hasSuffix(" excluded"): (.skip, s.excludeBases.count == 1 ? reason : "base excluded")
    case let r where r.hasPrefix("title has ") || r.hasPrefix("body has "): (.skip, "keyword in the title or body")
    case "CI running", "CI failing", "no checks": (.when, reason)
    case "changed files not known": (.skip, "files not known")
    case "more than 100 changed files": (.skip, "over 100 files")
    case let r where r.hasPrefix("changes "): (.skip, "changes a skip path")
    case "review sent for this commit and base", "review sent for this request": (.skip, "already sent")
    case "review queued, not sent yet": (.skip, "queued")
    case "review not sent after 5 tries": (.skip, "5 tries failed")
    default: nil
    }
}

@Test(arguments: reviewConfigs)
func theAutoReviewStepsTellWhatThePassDoes(_ c: ConfigFields) throws {
    let rule = AutoReviewRule(c), (passing, changes) = theirs(c.approve)
    guard Pass.approveRuns(c.approve, includeOff: false) else {
        #expect((passing.isEmpty ? [Theirs()] : passing).allSatisfy { $0.plan(c).isEmpty })
        #expect(rule.state.hasPrefix(c.approve.enabled ? String(StartPlan.text(c).prefix { $0 != "," }) : "Off: "))
        #expect(rule.steps.allSatisfy { $0.part.isOff && $0.outcomes.isEmpty })
        return
    }
    #expect(rule.state == "A pass runs every \(c.intervalMinutes) min while House Rules is started." && rule.steps.allSatisfy { !$0.part.isOff })
    var given: [AutoReviewRule.Step: Set<String>] = [:], approves: Set<Bool> = []
    func run(_ pr: Theirs) throws {
        let plan = pr.plan(c)
        try #require(plan.count == 1)
        switch plan[0] {
        case .skip(_, _, let reason, _):
            let (step, words) = try #require(shown(reason, c.approve), "no step for: \(reason)")
            let only = onRequestOnly.contains(words) ? AutoReviewRule.requestOnly : ""
            #expect(only.isEmpty || !pr.byAuthors)
            given[step, default: []].insert("\(step == .when ? "Waits" : "Skipped"): \(only)\(words)")
        case .approve: approves.insert(true)
        case .review: approves.insert(false)
        case .merge, .close: Issue.record("\(plan)")
        }
    }
    for start in passing {
        try run(start)
        for a in changes {
            for b in changes {
                var pr = start
                a(&pr); b(&pr)
                try run(pr)
            }
        }
    }
    var told: [AutoReviewRule.Step: Set<String>] = [:]
    for step in AutoReviewRule.Step.allCases {
        for outcome in rule[step].outcomes where outcome.part.title != "Not looked at" {
            #expect(Set(outcome.reasons).count == outcome.reasons.count && outcome.reasons.allSatisfy { outcome.phrase.contains($0) })
            let only = AutoReviewRule.requestOnly
            let each = outcome.reasons.flatMap { $0.hasPrefix(only) ? $0.dropFirst(only.count).components(separatedBy: ", ").map { only + $0 } : [$0] }
            told[step, default: []].formUnion(each.map { "\(outcome.part.title): \($0)" })
        }
    }
    #expect(told == given)
    #expect(approves == [rule[.then].part.symbol == "checkmark"])
}

@Test(arguments: reviewConfigs)
func theAutoReviewStepsTellWhatTheSearchFinds(_ c: ConfigFields) throws {
    let rule = AutoReviewRule(c), now = Date(timeIntervalSince1970: 1_800_000_000)
    guard Pass.approveRuns(c.approve, includeOff: false) else { return }
    let fields = GitHubData.searchFields(c.approve, now: now)
    func values(_ key: String, in name: String = "") -> Set<String> {
        Set(fields.filter { $0.hasPrefix(name) }.flatMap { $0.split(separator: " ") }.filter { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) })
    }
    func unseen(_ step: AutoReviewRule.Step) -> [String] { rule[step].outcomes.filter { $0.part.title == "Not looked at" }.flatMap(\.reasons) }
    let hours = try values("created:>=").map { try Int(now.timeIntervalSince(Date($0, strategy: .iso8601)) / 3600) }
    let asks = !values("author:", in: "asks=").isEmpty
    #expect(asks == c.approve.readsRequests)
    #expect(unseen(.who) == [c.approve.reviewer.isEmpty ? "people not in Authors" : "people in neither list"] + Set(hours).map { "older than \($0)\u{a0}h" })
    #expect(unseen(.place) == (values("org:").isEmpty ? [] : ["other owner"]))
    #expect([.skip, .when, .then].allSatisfy { unseen($0).isEmpty })
}

@Test func theShortTextOfAStepFollowsTheSettings() {
    func text(_ step: AutoReviewRule.Step, _ change: (inout ApproveSettings) -> Void) -> [String] { AutoReviewRule(reviewConfig(change))[step].outcomes.map(\.text) }
    #expect(text(.skip) { _ in } == ["draft, your own PR, a review that was sent or is queued"])
    #expect(text(.skip) { $0.skipDrafts = false } == ["your own PR, a review that was sent or is queued"])
    #expect(text(.skip) { everyRule(&$0); $0.reviewer = "" }
        == ["draft, your own PR, base main excluded, keyword in the title or body, changes a skip path, files not known, over 100 files"])
    #expect(text(.when) { _ in } == ["CI running, CI failing, no checks. The next pass checks again."])
    #expect(text(.when) { $0.requireCIGreen = false }.isEmpty && text(.place) { _ in }.isEmpty)
}
