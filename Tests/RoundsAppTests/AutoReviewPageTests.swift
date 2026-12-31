import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing

@MainActor private final class KeyWindow: NSWindow {
    // A test run is not the active app, so its window never gets the keyboard focus.
    override var isKeyWindow: Bool { true }
    // A sheet orders its window to the front, so the window is outside the screen.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// The real page in a window that never shows, with the settings in a temp folder.
@MainActor private final class Hosted {
    let model: SettingsModel
    let workflow: WorkflowModel
    let window: NSWindow
    private let host: NSHostingView<SettingsView>
    private let name: String, folder: URL

    init(_ change: (inout ApproveSettings) -> Void) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "settings").path
        let defaults = try #require(UserDefaults(suiteName: name))
        model = SettingsModel(defaults: defaults, importing: folder.appending(path: "config.json"))
        workflow = WorkflowModel(store: SharedStore(path: folder.appending(path: "auto-git.sqlite")))
        window = KeyWindow(contentRect: NSRect(x: -20_000, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: SettingsView(model: model, workflow: workflow, content: .page(.autoGit)))
        store(change)
        window.contentView = host
        show(.autoApprove)
    }

    func show(_ page: AutoGitSettingsPage) {
        host.rootView = SettingsView(model: model, workflow: workflow, content: .page(page))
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

    var elements: [Element] { Element(object: host).all }
    var texts: [String] { elements.flatMap { [$0.label, $0.text] } }

    /// Clicks the switch with this name for VoiceOver.
    func toggle(_ label: String) throws {
        let frame = try #require(elements.first { $0.label == label }, "\(label)").frame
        let control = try #require(views.first { $0 is NSSwitch && window.convertToScreen($0.convert($0.bounds, to: nil)).intersects(frame) })
        (control as! NSSwitch).performClick(nil)
        settle()
    }

    func image() throws -> Data {
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return try #require(image.representation(using: .png, properties: [:]))
    }

    var fields: [NSTextField] {
        views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }

    var views: [NSView] {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        return all(host)
    }

    func field(_ label: String) throws -> NSTokenField { try #require(fields.compactMap { $0 as? NSTokenField }.first { $0.cell?.accessibilityLabel() == label }) }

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

/// The rule is wider at once when its last owner or repository goes, so the page says it at once.
@MainActor @Test(arguments: [("Owners", "Empty: all. PRs in repos of every organization count."), ("Repositories", "Empty: all. Every repository of the owners counts.")])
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

/// With `ROUNDS_RENDER_DIR` set: the page in its states, for a look at the layout.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"] != nil))
func renderAutoReview() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"]!)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let full: (inout ApproveSettings) -> Void = {
        $0.authors = ["ana-park", "ben-ito", "cleo-m", "dev-omar", "eli-stone", "fay-wu", "gus-hale"]
        $0.requestAuthors = ["hana-lee", "ivo-ruiz", "jun-tan", "kai-berg"]
        ($0.owners, $0.repos) = (["acme"], ["acme/web", "acme/api", "acme/mobile-app", "acme/customer-data-platform"])
        ($0.skipPaths, $0.reviewer) = ((1...25).map { "**/folder-\($0)/**" }, "bot:Reviewer")
    }
    let states: [(String, NSSize, (inout ApproveSettings) -> Void)] = [
        ("bot", NSSize(width: 730, height: 856), full), ("approve", NSSize(width: 730, height: 856), { full(&$0); $0.reviewer = "" }),
        ("off", NSSize(width: 730, height: 856), { full(&$0); $0.enabled = false }), ("empty", NSSize(width: 730, height: 856), { _ in }),
        ("no-bot", NSSize(width: 730, height: 856), { full(&$0); $0.reviewer = ApproveSettings.noBot }), ("narrow", NSSize(width: 370, height: 1500), full),
    ]
    for (name, size, change) in states {
        let page = try Hosted(change)
        defer { page.close() }
        page.window.setContentSize(size)
        page.workflow.orca = .running
        try page.model.save { $0.events.command = Orca.command }
        for dark in [false, true] {
            page.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            page.settle()
            try page.image().write(to: dir.appending(path: "auto-review-\(name)\(dark ? "-dark" : "").png"))
        }
    }
}
