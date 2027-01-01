import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// A list page in the sidebar of the Rounds window. The raw value is the `--demo-scene` name. House Rules owns the names and the
/// views; Rounds puts them in its sidebar.
public enum Page: String, CaseIterable, Identifiable {
    /// In sidebar order; the View menu opens them with Command-1 to Command-3. A dry run is a part of Activity (D55).
    case myPRs = "my-prs", activity, merged

    public var id: Self { self }

    public var title: String {
        switch self {
        case .myPRs: "My PRs"
        case .activity: "Activity"
        case .merged: "Merged"
        }
    }

    public var symbol: String {
        switch self {
        case .myPRs: "arrow.triangle.pull"
        // Not `clock` and `chart.bar`: in Rounds those are the Aged tile and the History page (D55).
        case .activity: "list.bullet.rectangle"
        case .merged: "arrow.triangle.merge"
        }
    }

    /// The Command key that opens the page.
    var key: KeyEquivalent? {
        switch self {
        case .myPRs: "1"
        case .activity: "2"
        case .merged: "3"
        }
    }
}

/// A list page of the Rounds window. Rounds shows it only while House Rules is on.
public struct AutoGitListPage: View {
    private let page: Page
    private let model = AutoGitModel.shared

    public init(page: Page) { self.page = page }

    public var body: some View {
        switch page {
        case .myPRs: MyPRsPage(model: model.prs, list: model.lists.myPRs) { await model.manual($0) }
        case .activity: ActivityPage(model: model.activity, dryRun: model.dryRun, workflow: model.workflow, list: model.lists.activity,
                                     openPage: AutoGitFeature.showPage)
        case .merged: MergedPage(model: model.merged)
        }
    }
}

/// The state of Automation with Start or Stop, at the leading edge of the toolbar on every page of the Rounds window (WIN-2, D53,
/// D88). A click on the state opens the page Automation. Rounds shows it only while Automation is on.
public struct AutoGitToolbarItem: ToolbarContent {
    private let isNarrow: Bool

    public init(isNarrow: Bool) { self.isNarrow = isNarrow }

    public var body: some ToolbarContent {
        // Two items: the toolbar does not measure an item again when its text changes while the sidebar moves, and the next item is then over it.
        if isNarrow { item } else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            AutoGitStateLine(model: AutoGitModel.shared, layout: .toolbar(isNarrow: isNarrow),
                             textAction: { AutoGitFeature.showPage(AutoGitSettingsPage.autoApprove.rawValue) })
                .padding(.horizontal, Space.xs)
        }
        // The other items go to the overflow menu before it.
        .visibilityPriority(.high)
    }
}
