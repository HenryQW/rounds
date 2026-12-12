import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// A page of the Pull Requests window's sidebar. The raw value is the `--demo-scene` name.
enum Page: String, CaseIterable, Identifiable {
    /// In sidebar order; the View menu opens them with Command-1 to Command-3. A dry run is a part of Activity (D55).
    case myPRs = "my-prs", activity, merged

    var id: Self { self }

    var title: String {
        switch self {
        case .myPRs: "My PRs"
        case .activity: "Activity"
        case .merged: "Merged"
        }
    }

    var symbol: String {
        switch self {
        case .myPRs: "arrow.triangle.pull"
        // Not `clock` and `chart.bar`: in Rounds those are the Aged tile and the History page of Settings (D55).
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

/// The Pull Requests window's state: its page, and the list state of each list page, kept while the window is closed.
@MainActor @Observable
final class WindowModel {
    static let id = "main"

    /// Optional, as `List` selection is.
    var page: Page? = .myPRs
    /// The sidebar button under the pointer, which then shows the grey hover fill.
    var hovered: String?
    let myPRs = PRListState()
    let activity = PRListState()
}

/// One window with a sidebar (D15): the list pages, and at its foot the way to the House Rules pages of Rounds Settings
/// (D50). A Dock icon and Command-Tab while it is open.
struct MainView: View {
    @Bindable var model: AutoGitModel
    @Bindable var window: WindowModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView {
            List(selection: $window.page) {
                Section("Pull requests") {
                    ForEach(Page.allCases) { page in
                        Label(page.title, systemImage: page.symbol)
                            .badge(page == .myPRs ? model.prs.prs.count : 0)
                            .tag(page)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 8) { header }
            .safeAreaInset(edge: .bottom) { settingsButton.padding(.bottom, 8) }
            .navigationSplitViewColumnWidth(230)
        } detail: {
            let page = window.page ?? .myPRs
            Group {
            switch page {
            case .myPRs: MyPRsPage(model: model.prs, list: window.myPRs) { await model.manual($0) }
            // In a dry run, the note of a rule that is off links to its page of Rounds Settings.
            case .activity: ActivityPage(model: model.activity, dryRun: model.dryRun, list: window.activity) {
                if let page = AutoGitSettingsPage(rawValue: $0) { showSettings(page) }
            }
            case .merged: MergedPage(model: model.merged)
            }
            }
            .noToolbarBackground()
        }
        // Tall enough for the sidebar's head, every page and its foot, with no scrolling.
        .frame(minWidth: 600, minHeight: 456)
        .onAppear {
            if !Demo.isOn || Demo.takesFocus { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    /// The sidebar's head: the state of House Rules with Start or Stop (WIN-2, D53). The window title names House Rules.
    private var header: some View {
        AutoGitStateLine(model: model).controlSize(.small).padding(.horizontal, 16)
    }

    /// The House Rules settings are pages of Rounds Settings: one Settings window for the whole app (D50).
    private var settingsButton: some View {
        footButton("Settings…", "gearshape", id: "settings", help: "Open the House Rules pages of Rounds Settings") { showSettings(.autoGit) }
    }

    private func showSettings(_ page: AutoGitSettingsPage) {
        AutoGitFeature.selectSettingsPage(page)
        openSettings()
    }

    private func footButton(_ title: String, _ symbol: String, id: String, help: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // The icon centres at 26 pt and the text starts at 40 pt, as in the sidebar items.
            HStack(spacing: 4) {
                Image(systemName: symbol).frame(width: 20)
                Text(title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .hoverFill(window.hovered == id)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { if $0 { window.hovered = id } else if window.hovered == id { window.hovered = nil } }
        .help(help)
        .padding(.horizontal, 8)
    }

}

private extension View {
    /// The active window draws the toolbar background over the page from 5 pt left of the sidebar edge (macOS 27),
    /// a step at the corner (WIN-5). Without it, the page runs up under the title, as the sidebar does.
    @ViewBuilder func noToolbarBackground() -> some View {
        if #available(macOS 15, *) { toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { self }
    }
}
