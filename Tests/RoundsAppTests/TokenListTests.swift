import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing

@MainActor private final class KeyWindow: NSWindow {
    // A test run is not the active app, so its window never gets the keyboard focus.
    override var isKeyWindow: Bool { true }
}

/// Real lists in a window that never shows, with the settings in a temp folder.
@MainActor private final class Hosted {
    let model: SettingsModel
    let window: NSWindow
    private let host: NSHostingView<AnyView>
    private let name: String, folder: URL

    init(_ change: (inout ApproveSettings) -> Void) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "settings").path
        let defaults = try #require(UserDefaults(suiteName: name))
        model = SettingsModel(defaults: defaults, importing: folder.appending(path: "config.json"))
        window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host
        store(change)
        model.load()
        model.undoManager = window.undoManager
        show()
    }

    func show() {
        host.rootView = AnyView(Form {
            TokenList(title: "Authors", placeholder: "None. Type a GitHub login.", path: \.approve.authors, add: Validation.add(login:to:),
                      settings: model, model: model.authors)
            TokenList(title: "Keyword", placeholder: "Off. Type a keyword.", path: \.approve.skipKeywords, add: Validation.add(keyword:to:),
                      settings: model, model: model.keywords)
            TextField("Plain", text: model.text(.reviewBody))
        }.formStyle(.grouped))
        settle()
    }

    func hide() {
        host.rootView = AnyView(Text("Another page"))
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
        model.defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }

    func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
    }

    var fields: [NSTextField] {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        return all(host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }

    func field(_ label: String) throws -> NSTokenField { try #require(fields.compactMap { $0 as? NSTokenField }.first { $0.accessibilityLabel() == label }) }

    /// The names of the tokens, then the typed text.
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

    /// Command-Z and Command-Shift-Z go up from the view with the focus.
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
    page.hide()
    page.show()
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
    // The next name follows at once, and a name typed again is text and not the token.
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
    // A private pasteboard: the one of the user stays as it is.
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

/// An input method shows text that is not final yet, so a change from outside waits for it.
@MainActor @Test func aChangeFromOutsideWaitsForMarkedText() throws {
    let page = try Hosted { $0.skipKeywords = ["wip"] }
    defer { page.close() }
    let editor = try page.edit("Keyword"), here = NSRange(location: NSNotFound, length: 0)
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
