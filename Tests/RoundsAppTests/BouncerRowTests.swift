import Foundation
import RoundsCore
import Testing
@testable import Rounds

@Test @MainActor func bouncerDisclosureStaysManualDuringSearchAndLastCall() throws {
    func session(_ id: String, _ title: String, parent: String? = nil) throws -> SessionRow {
        var fields: [String: Any] = ["sessionId": id, "cwd": "/repo", "title": title, "isArchived": false, "lastActivityAt": 0]
        if let parent { fields["spawnedFrom"] = ["sessionId": parent] }
        let desktop = try DesktopSession(json: JSONSerialization.data(withJSONObject: fields))
        return SessionRow(session: desktop, status: SessionStatus(parent == nil ? .working : .needsInput, parent == nil ? "Agent" : "", since: .distantPast))
    }
    let owner = try session("owner", "🚪 Bouncer repo")
    var bartender = try session("child", "!🍸 [T-1] [Dev] Fix login", parent: owner.id)
    bartender.barbacks = 2
    let side = try session("side", "Check login", parent: owner.id)
    let groups = group([owner, bartender, side], query: "login")
    let row = try #require(projectSections(groups, filter: .yourTurn) { $0 }.first?.rows.first)
    let state = PanelState()
    #expect(!state.isExpanded(row, searching: false))
    #expect(state.visibleChildren(row, searching: false).map(\.id) == [side.id])
    #expect(!state.isExpanded(row, searching: true))
    #expect(row.subtitle(folded: true, label: row.status.label) == "Working · 1 session · 0/1 Bartender · 2 Barbacks · repo")
    state.expanded.insert(row.id)
    #expect(state.isExpanded(row, searching: true))
    #expect(Set(state.visibleChildren(row, searching: true).map(\.id)) == [side.id, bartender.id])
    #expect(bartender.openLabel == "Open Bouncer in Claude")
    state.expanded.remove(row.id)
    #expect(!state.isExpanded(row, searching: true))
}
