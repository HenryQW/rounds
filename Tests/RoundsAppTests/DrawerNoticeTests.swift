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
