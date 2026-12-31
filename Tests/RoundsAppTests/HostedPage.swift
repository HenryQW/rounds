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
@MainActor final class Hosted {
    let model: SettingsModel
    let workflow: WorkflowModel
    let window: NSWindow
    private let host: NSHostingView<SettingsView>
    private let name: String, folder: URL

    init(_ page: AutoGitSettingsPage, _ change: (inout ConfigFields) -> Void) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "settings").path
        let defaults = try #require(UserDefaults(suiteName: name))
        model = SettingsModel(defaults: defaults, importing: folder.appending(path: "config.json"))
        workflow = WorkflowModel(store: SharedStore(path: folder.appending(path: "auto-git.sqlite")))
        window = KeyWindow(contentRect: NSRect(x: -20_000, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: SettingsView(model: model, workflow: workflow, content: .page(.autoGit)))
        storeFields(change)
        window.contentView = host
        show(page)
    }

    func show(_ page: AutoGitSettingsPage) {
        host.rootView = SettingsView(model: model, workflow: workflow, content: .page(page))
        settle()
    }

    /// Writes the settings as another program does.
    func storeFields(_ change: (inout ConfigFields) -> Void) {
        var c = saved
        change(&c)
        try! ConfigDocument.load(from: model.defaults, importing: model.importURL).save(c, to: model.defaults)
    }

    var saved: ConfigFields { (try? ConfigDocument.load(from: model.defaults, importing: model.importURL).fields) ?? ConfigFields() }

    func close() {
        window.contentView = nil
        model.defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }

    func settle(_ seconds: Double = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.layoutSubtreeIfNeeded()
        // A save in the layout must not share an undo group with the next step, as it does not between two events of the app.
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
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

    /// A field that is not a list. SwiftUI gives its name to the accessibility tree only.
    func plainField(_ label: String) throws -> NSTextField {
        let frame = try #require(elements.first { $0.label == label && $0.role == "AXTextField" }, "\(label)").frame
        return try #require(fields.first { !($0 is NSTokenField) && window.convertToScreen($0.convert($0.bounds, to: nil)).intersects(frame) })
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
