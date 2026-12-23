import AutoGitCore
import SwiftUI
import Testing
@testable import AutoGit

/// A narrow row grows to show each reason in full (D66). With a "+N" fold, all of them take one line.
@Test @MainActor func aNarrowRowWrapsItsReasons() {
    func height(_ reasons: [String]) -> CGFloat {
        let row = PRRow(id: "1", mark: .ciFailing, title: "Title", subtitle: "acme/app #1",
                        reasons: reasons.map(Chip.reason))
        return NSHostingController(rootView: PRRowText(row: row)).sizeThatFits(in: CGSize(width: 200, height: 1000)).height
    }
    let one = height(["changes requested"])
    #expect(height(["changes requested", "merge conflicts", "2 unresolved review threads", "CI failing"]) > one + 20)
}
