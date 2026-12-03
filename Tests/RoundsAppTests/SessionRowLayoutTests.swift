import AppKit
import SwiftUI
import Testing
@testable import Rounds

@Test @MainActor func narrowWaitingRowKeepsRoomForItsReason() throws {
    _ = NSApplication.shared
    let row = try #require(Demo.rows().claude.first { $0.status.state == .needsInput })
    let reason = "Approval needed before the next step can update the project settings."
    let host = NSHostingController(rootView: SessionRowView(row: row, subtitle: reason, state: PanelState()))
    let compact = host.sizeThatFits(in: CGSize(width: 300, height: 500))
    let regular = host.sizeThatFits(in: CGSize(width: 620, height: 500))
    #expect(compact.width <= 300)
    #expect(compact.height > regular.height)
    host.rootView = SessionRowView(row: row, subtitle: "Approval needed", state: PanelState())
    #expect(compact.height > host.sizeThatFits(in: CGSize(width: 300, height: 500)).height)
}
