import AppKit
@testable import AutoGit
@testable import AutoGitCore
import RoundsUI
import SwiftUI
import Testing

/// The House Rules group of the Tickets page in a wide card, as Settings shows it (SET-9).
@MainActor private func tickets(connected: String?, _ change: (inout ConfigFields) -> Void = { _ in }) throws -> Hosted {
    let page = try Hosted(.autoGit, change)
    page.show(SettingsPageForm("Tickets", "", isWide: true) { SettingsView(model: page.model, workflow: page.workflow, content: .linear(connected: connected)) })
    return page
}

private let newline = #selector(NSResponder.insertNewline(_:))

@MainActor @Test func aTypedTeamKeyIsSavedInUpperCaseAndAWrongOneStaysAsText() throws {
    Element.turnOn()
    let page = try tickets(connected: "acme")
    defer { page.close() }
    try page.type("abc", in: "Team keys")
    try page.key(newline)
    #expect(try page.saved.linearTeamKeys == ["ABC"] && page.shows("Team keys") == ["ABC"])
    try page.type("W-1", in: "Team keys")
    try page.key(newline)
    #expect(try page.saved.linearTeamKeys == ["ABC"] && page.shows("Team keys") == ["ABC", "text:W-1"])
    #expect(page.texts.contains(ConfigError.invalidTeamKey("W-1").localizedDescription))
}

@MainActor @Test func theTeamKeysSayWhichKeysLink() throws {
    Element.turnOn()
    let page = try tickets(connected: "acme")
    defer { page.close() }
    let all = "Empty: all. The keys of every team link."
    func links() -> [String] { LinearKeys.extract(title: "ABC-1 XYZ-2", branch: "", body: "", teamKeys: page.saved.linearTeamKeys) }
    #expect(try page.field("Team keys").placeholderString == "All. Type a team key.")
    #expect(page.texts.contains(all) && links() == ["ABC-1", "XYZ-2"])
    try page.type("ABC", in: "Team keys")
    try page.key(newline)
    #expect(!page.texts.contains(all) && page.texts.contains("Only keys of these teams link. Empty: all teams.") && links() == ["ABC-1"])
}

@MainActor @Test func theWorkspaceShowsOnlyWithNoConnectedOneAndTheFieldsAlign() throws {
    let page = try tickets(connected: "acme") { $0.linearTeamKeys = ["ABC"] }
    defer { page.close() }
    #expect(page.fields.count == 1)
    page.show(SettingsPageForm("Tickets", "", isWide: true) { SettingsView(model: page.model, workflow: page.workflow, content: .linear(connected: nil)) })
    for width in [640.0, 420] {
        page.window.setContentSize(NSSize(width: width, height: 480))
        page.settle()
        let edges = page.fields.map { $0.convert($0.bounds, to: nil).minX }
        #expect(edges.count == 2 && edges.first == edges.last, "\(width): \(edges)")
    }
}

@MainActor @Test func aConnectedLinearSavesTheTypedWorkspace() throws {
    Element.turnOn()
    let page = try tickets(connected: nil)
    defer { page.close() }
    let undo = UndoManager()
    page.model.undoManager = undo
    let field = try page.plainField("Workspace")
    page.window.makeFirstResponder(field)
    try #require(field.currentEditor() as? NSTextView).insertText("acme", replacementRange: NSRange(location: NSNotFound, length: 0))
    page.settle()
    #expect(page.saved.linearWorkspace.isEmpty && page.model.drafts[.workspace] == "acme")
    page.show(SettingsPageForm("Tickets", "", isWide: true) { SettingsView(model: page.model, workflow: page.workflow, content: .linear(connected: "other")) })
    #expect(page.saved.linearWorkspace == "acme" && page.model.drafts.isEmpty)
    // The field is gone, so Undo must not change it.
    if undo.canUndo { undo.undo() }
    #expect(page.saved.linearWorkspace == "acme")
}

@MainActor @Test func withNoWorkspaceThePageDoesNotSayThatKeysLink() throws {
    Element.turnOn()
    let page = try tickets(connected: nil)
    defer { page.close() }
    #expect(!page.texts.contains { $0.contains("The keys of every team link.") })
    #expect(try page.field("Team keys").textColor == .secondaryLabelColor)
    page.model.change(\.linearWorkspace, "acme")
    page.settle()
    #expect(page.texts.contains("Empty: all. The keys of every team link."))
    #expect(try page.field("Team keys").textColor == .labelColor)
}
