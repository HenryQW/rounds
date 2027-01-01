import AutoGit
import RoundsUI

/// A row in the sidebar of the Rounds window (spec 5.4): one page, or a page with a tab for each `SettingsPage`. The row comes
/// from the page that shows, so the saved page, the links and the keys need only the page.
struct PageRow: Identifiable, Equatable {
    let title: String, symbol: String, pages: [SettingsPage]
    /// A click on the row opens the first tab.
    var id: SettingsPage { pages[0] }
    var hasTabs: Bool { pages.count > 1 }

    /// Each page is in one row.
    static let all = [
        PageRow(title: "Pull Requests", symbol: "arrow.triangle.pull", pages: [.myPRs, .activity, .merged]),
        PageRow(title: "AI Agents", symbol: "sparkles", pages: [.quota, .agents, .organizations, .history]),
        PageRow(title: "Automation", symbol: "timer", pages: [.autoApprove, .autoMerge, .workflow, .autoGit]),
        PageRow(title: "Notifications", symbol: "bell", pages: [.notifications]),
        PageRow(title: "Tickets", symbol: "ticket", pages: [.tickets]),
        PageRow(title: "This Mac", symbol: "desktopcomputer", pages: [.awake, .dark]),
        PageRow(title: "General", symbol: "gearshape", pages: [.general, .pill, .filters, .keys]),
    ]

    /// The rows with House Rules on or off: a row with no page that shows goes.
    static func shown(houseRules on: Bool) -> [PageRow] { all.filter { !$0.tabs(houseRules: on).isEmpty } }

    func tabs(houseRules on: Bool) -> [SettingsPage] { pages.filter { $0.shown(houseRules: on) == $0 } }
}

extension SettingsPage {
    var row: PageRow { PageRow.all.first { $0.pages.contains(self) }! }

    /// The state in the tab of a page with a switch. Keep Awake has no switch: it is on while something keeps the Mac awake.
    /// nil for a page with no state, and for a rule whose settings cannot be read.
    @MainActor func isOn(awake: KeepAwake = .shared, dark: DarkScreens = .shared) -> Bool? {
        switch self {
        case .autoApprove, .autoMerge, .workflow: autoGitPage.flatMap(AutoGitFeature.isOn)
        case .awake: awake.holder(dark) != nil
        case .dark: dark.isDark || dark.followsSharing
        default: nil
        }
    }

    @MainActor func tab(awake: KeepAwake = .shared, dark: DarkScreens = .shared) -> PageTab<SettingsPage> { PageTab(self, title, isOn: isOn(awake: awake, dark: dark)) }
}
