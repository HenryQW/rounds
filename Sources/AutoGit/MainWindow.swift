import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// A page of the House Rules window's sidebar. The raw value is the `--demo-scene` name.
enum Page: String, CaseIterable, Identifiable {
    /// In sidebar order; the View menu opens them with Command-1 to Command-4.
    case myPRs = "my-prs", dryRun = "dry-run", activity, merged

    var id: Self { self }

    var title: String {
        switch self {
        case .myPRs: "My PRs"
        case .dryRun: "Dry Run"
        case .activity: "Activity"
        case .merged: "Merged"
        }
    }

    var symbol: String {
        switch self {
        case .myPRs: "arrow.triangle.pull"
        case .dryRun: "eye"
        case .activity: "clock"
        case .merged: "chart.bar"
        }
    }

    /// The Command key that opens the page.
    var key: KeyEquivalent? {
        switch self {
        case .myPRs: "1"
        case .dryRun: "2"
        case .activity: "3"
        case .merged: "4"
        }
    }
}

/// The House Rules window's state: its page, and the list state of each list page, kept while the window is closed.
@MainActor @Observable
final class WindowModel {
    static let id = "main"

    /// Optional, as `List` selection is.
    var page: Page? = .myPRs
    /// The sidebar button under the pointer, which then shows the grey hover fill.
    var hovered: String?
    let myPRs = PRListState()
    let dryRun = PRListState()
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
            // The note of a function that is off links to its page of Rounds Settings.
            case .dryRun: DryRunPage(model: model.dryRun, list: window.dryRun) { if let page = AutoGitSettingsPage(rawValue: $0) { showSettings(page) } }
            case .activity: ActivityPage(model: model.activity, list: window.activity)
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

    /// The sidebar's head: the app icon, name and version.
    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("House Rules").font(.headline)
                Text("Version \(Self.version)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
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
