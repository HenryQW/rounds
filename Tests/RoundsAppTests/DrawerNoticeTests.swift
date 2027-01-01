import SwiftUI
import Testing
@testable import Rounds

@Test @MainActor func drawerNoticeShowsOnlyErrors() {
    func size(_ banner: String?) -> CGSize {
        let model = AppModel(banner: banner)
        #expect(!model.claudeOn)
        return NSHostingController(rootView: DrawerNotice(model: model)).sizeThatFits(in: CGSize(width: 600, height: 100))
    }
    #expect(size(nil) == .zero)
    #expect(size("2 sessions unreadable").width > 0)
}

/// The window takes its smallest height from the height of its parts with no width.
@Test @MainActor func aLongNoticeDoesNotMakeTheWindowTall() {
    let notice = DrawerNotice(model: AppModel(banner: "Orca could not open this chat. Open Orca on sample-server and try again."))
    #expect(NSHostingController(rootView: notice).sizeThatFits(in: CGSize(width: 1, height: 1)).height < 60)
}
