import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import TestDefaults
import Testing

@MainActor final class PageWindow: NSWindow {
    // A test run is not the active app, so its window never gets the keyboard focus.
    var isKey = true
    override var isKeyWindow: Bool { isKey }
    // A sheet orders its window to the front, so the window is outside the screen.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// A view as VoiceOver finds it. SwiftUI puts its views in the accessibility tree only for an app that asks for it; the tree
/// of the own process needs no permission.
@MainActor struct Element {
    let object: NSObject

    private func value(_ key: String) -> Any? { object.responds(to: Selector((key))) ? object.value(forKey: key) : nil }
    var role: String { value("accessibilityRole") as? String ?? "" }
    var isButton: Bool { role == "AXButton" }
    /// The name of a menu is an attributed string.
    var label: String { ["accessibilityLabel", "accessibilityTitle"].map { value($0) as? String ?? (value($0) as? NSAttributedString)?.string ?? "" }.joined() }
    var text: String { value("accessibilityValue") as? String ?? "" }
    /// The value of an element with no role.
    var valueWords: String { value("accessibilityValueDescription") as? String ?? "" }
    var help: String { value("accessibilityHelp") as? String ?? "" }
    var actions: [String] { (value("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name) }
    var frame: NSRect { (value("accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    var isEnabled: Bool { value("isAccessibilityEnabled") as? Bool ?? true }
    func press() { _ = object.perform(Selector(("accessibilityPerformPress"))) }
    var all: [Element] { [self] + (value("accessibilityChildren") as? [NSObject] ?? []).flatMap { Element(object: $0).all } }
    var buttons: [Element] { all.filter(\.isButton) }

    static func turnOn() {
        _ = (NSApplication.shared as NSObject).perform(Selector(("accessibilitySetValue:forAttribute:")), with: true as NSNumber, with: "AXEnhancedUserInterface" as NSString)
    }
}

func samplePR(_ repo: String = "acme/api", base: String = "dev", labels: [String] = ["ready", "go"], _ change: (inout PullRequest) -> Void = { _ in }) -> PullRequest {
    var p = PullRequest(repo: repo, number: 7, title: "fix", url: URL(string: "https://github.com/\(repo)/pull/7")!, base: base, isDraft: false,
                        updatedAt: .distantPast, reviewDecision: "APPROVED", approvals: 1, rollupState: "SUCCESS", linearKeys: [], headOid: "abc",
                        mergeStateStatus: "CLEAN", unresolvedThreads: 0, labels: labels, defaultMergeMethod: "SQUASH")
    change(&p)
    return p
}

/// One PR with no block of its own, and one for each other value of each field that a rule reads.
func prVariants(_ repo: String, base: String, labels: [String]) -> [PullRequest] {
    let changes: [(inout PullRequest) -> Void] = [{ _ in }, { $0.isDraft = true }, { $0.unresolvedThreads = 2 }, { $0.defaultMergeMethod = "ODD" }]
        + [nil, "PENDING", "FAILURE"].map { v in { $0.rollupState = v } }
        + [nil, "CHANGES_REQUESTED"].map { v in { $0.reviewDecision = v } }
        + ["BEHIND", "DIRTY", "BLOCKED", "UNSTABLE", "UNKNOWN", "HAS_HOOKS"].map { v in { $0.mergeStateStatus = v } }
    return changes.map { samplePR(repo, base: base, labels: labels, $0) }
}

/// The event command and Orca of a page in a test: no test runs the real ones.
@MainActor final class TestOrca {
    var command: [String] = Orca.command
    var state = Orca.State.running
    var bots = [Orca.Bot(name: "Builder", specialty: ""), Orca.Bot(name: "Reviewer", specialty: "")]
    var sendError: String?
    private(set) var sent: [EventPayload] = []

    var programs: EventPrograms {
        EventPrograms(command: { self.command }, state: { _ in self.state }, bots: { _ in self.bots }, send: { payload, _ in
            self.sent.append(payload)
            return self.sendError
        })
    }
}

@MainActor final class Hosted {
    let orca = TestOrca()
    let store: SharedStore
    let model: SettingsModel
    let workflow: WorkflowModel
    let window: PageWindow
    private let host: NSHostingView<AnyView>
    private let folder: URL

    init(_ page: AutoGitSettingsPage, orca state: Orca.State = .running, _ change: (inout ConfigFields) -> Void) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = SettingsModel(defaults: MemoryDefaults(), importing: folder.appending(path: "config.json"))
        orca.state = state
        store = SharedStore(path: folder.appending(path: "auto-git.sqlite"))
        workflow = WorkflowModel(store: store, programs: orca.programs)
        window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(EmptyView()))
        storeFields(change)
        window.contentView = host
        show(page)
    }

    func show(_ page: AutoGitSettingsPage) {
        show(SettingsView(model: model, workflow: workflow, content: .page(page)))
    }

    func show(_ view: some View) {
        host.rootView = AnyView(view)
        settle()
    }

    func storeFields(_ change: (inout ConfigFields) -> Void) {
        var c = saved
        change(&c)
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

    /// SwiftUI gives the name of a text field to the accessibility tree only.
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
