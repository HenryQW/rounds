import AppKit
import AutoGitCore
import SwiftUI
import Testing
@testable import AutoGit

@MainActor @Observable private final class Names {
    var items = (1...30).map { "user-\($0)" }
}

/// The editor as Settings shows it: in a grouped Form, which turns off the scrolling of a list in its rows (SET-4).
private struct EditorPage: View {
    let names: Names
    let model: ListEditorModel
    let table: Bool

    var body: some View {
        Form {
            ListEditor(title: "Authors", help: "Help.", placeholder: "GitHub login", items: names.items, model: model,
                       add: Validation.add(login:to:), save: { names.items = $0 },
                       columns: table ? ListEditor.Columns(item: "Name", detail: "Label") { _ in AnyView(Text("x")) } : nil)
                .section()
            Section { Text("Below").frame(height: 400) }
        }
        .formStyle(.grouped)
    }
}

@MainActor @Test(arguments: [false, true]) func aLongListScrollsAndShowsANewOrDuplicateName(table: Bool) throws {
    let names = Names(), model = ListEditorModel()
    let view = NSHostingView(rootView: EditorPage(names: names, model: model, table: table))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
    }
    settle()
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let list = try #require(all(view).compactMap { $0 as? NSTableView }.first)
    let page = try #require(all(view).compactMap { $0 as? NSScrollView }.first { !($0.documentView is NSTableView) })
    func shows(_ row: Int) -> Bool { list.visibleRect.insetBy(dx: 0, dy: -1).contains(list.rect(ofRow: row)) }
    func wheel(_ points: Int32) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0))
        list.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        settle()
    }
    func submit(_ name: String) throws {
        model.input = name
        settle()
        let field = try #require(all(view).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.stringValue == name })
        window.makeFirstResponder(field)
        try #require(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        settle()
    }

    #expect(!shows(29))
    try wheel(-5000)
    #expect(shows(29))
    #expect(page.contentView.bounds.minY == 0)
    try wheel(-40)
    #expect(page.contentView.bounds.minY > 0, "at its end the list gives the scroll to the page")

    window.makeFirstResponder(list)
    list.scrollRowToVisible(0)
    list.selectRowIndexes([0], byExtendingSelection: false)
    for _ in 0..<12 {
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil, characters: "\u{F701}",
                                    charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125)
        list.keyDown(with: try #require(down))
    }
    settle()
    #expect(list.selectedRow == 12)
    #expect(shows(12))

    try submit("USER-2")
    #expect(model.error == "\"USER-2\" is already in the list.")
    #expect(model.selection == ["user-2"])
    #expect(shows(1))

    try submit("user-31")
    #expect(model.error == nil)
    #expect(model.selection == ["user-31"])
    #expect(shows(30))
}
