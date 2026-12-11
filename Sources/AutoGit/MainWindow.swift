import AppKit
import AutoGitCore
import Observation
import SwiftUI

/// A page of the Auto Git window's sidebar. The raw value is the `--demo-scene` name.
enum Page: String, CaseIterable, Identifiable {
    case myPRs = "my-prs", dryRun = "dry-run", activity, merged
    case general, autoApprove = "auto-approve", autoMerge = "auto-merge", linear

    var id: Self { self }
    /// The list pages, in sidebar order; the View menu opens them with Command-1 to Command-4.
    static let lists: [Page] = [.myPRs, .dryRun, .activity, .merged]
    /// The Settings pages, in sidebar order; Settings… (Command-comma) opens General.
    static let settings: [Page] = [.general, .autoApprove, .autoMerge, .linear]

    var isSetting: Bool { Self.settings.contains(self) }

    var title: String {
        switch self {
        case .myPRs: "My PRs"
        case .dryRun: "Dry Run"
        case .activity: "Activity"
        case .merged: "Merged"
        case .general: "General"
        case .autoApprove: "Auto Approve"
        case .autoMerge: "Auto Merge"
        case .linear: "Linear"
        }
    }

    var symbol: String {
        switch self {
        case .myPRs: "arrow.triangle.pull"
        case .dryRun: "eye"
        case .activity: "clock"
        case .merged: "chart.bar"
        case .general: "gearshape"
        case .autoApprove: "checkmark.circle"
        case .autoMerge: "arrow.triangle.merge"
        case .linear: "ticket"
        }
    }

    /// The Command key that opens the page; nil for the Settings pages that only the sidebar opens.
    var key: KeyEquivalent? {
        switch self {
        case .myPRs: "1"
        case .dryRun: "2"
        case .activity: "3"
        case .merged: "4"
        case .general: ","
        case .autoApprove, .autoMerge, .linear: nil
        }
    }
}

/// The Auto Git window's state: its page, and the list state of each list page, kept while the window is closed.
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

/// One window with a sidebar (D15): the list pages, then Settings. A Dock icon and Command-Tab while it is open.
struct MainView: View {
    @Bindable var model: AppModel
    @Bindable var window: WindowModel

    var body: some View {
        NavigationSplitView {
            List(selection: $window.page) {
                Section("Pull requests") {
                    ForEach(Page.lists) { page in
                        Label(page.title, systemImage: page.symbol)
                            .badge(page == .myPRs ? model.prs.prs.count : 0)
                            .tag(page)
                    }
                }
                Section("Settings") {
                    ForEach(Page.settings) { page in
                        Label(page.title, systemImage: page.symbol).tag(page)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 8) { header }
            .safeAreaInset(edge: .bottom) { VStack(spacing: 0) { reportBug; Signature() } }
            .navigationSplitViewColumnWidth(230)
        } detail: {
            let page = window.page ?? .myPRs
            Group {
            switch page {
            case .myPRs: MyPRsPage(model: model.prs, list: window.myPRs) { await model.manual($0) }
            case .dryRun: DryRunPage(model: model.dryRun, list: window.dryRun) { if let page = Page(rawValue: $0) { window.page = page } }
            case .activity: ActivityPage(model: model.activity, list: window.activity)
            case .merged: MergedPage(model: model.merged)
            // One branch for every Settings page, so a change of page keeps the view and its save bar.
            case .general, .autoApprove, .autoMerge, .linear: SettingsView(model: model.settings, page: page)
            }
            }
            .noToolbarBackground()
        }
        // Tall enough for the sidebar's head, every page and its foot, with no scrolling.
        .frame(minWidth: 600, minHeight: 456)
        .onAppear {
            // A regular app while the window is open: a Dock icon, Command-Tab and the app menus (as Rounds Settings does).
            AutoGitFeature.windowIsOpen = true
            NSApp.setActivationPolicy(.regular)
            if !Demo.isOn || Demo.takesFocus { NSApp.activate(ignoringOtherApps: true) }
        }
        .onDisappear {
            AutoGitFeature.windowIsOpen = false
            if !AutoGitFeature.hostWindowIsOpen() { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// The sidebar's head: the app icon, name and version.
    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Auto Git").font(.headline)
                Text("Version \(Self.version)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// Opens a new GitHub issue with the versions filled in.
    private var reportBug: some View {
        footButton("Report a Bug", "ladybug", id: "bug", help: "Open a new GitHub issue with the versions filled in") {
            NSWorkspace.shared.open(Self.bugReportURL)
        }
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

    /// A new issue in the Rounds repository, with the Rounds and macOS versions in the body.
    private static var bugReportURL: URL {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let body = """
            **Versions**
            - Rounds \(version) (\(build)), Auto Git
            - macOS \(ProcessInfo.processInfo.operatingSystemVersionString)

            **What happened**


            **Steps to reproduce**

            """
        var components = URLComponents(string: "https://github.com/HenryQW/rounds/issues/new")!
        components.queryItems = [URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body)]
        return components.url!
    }
}

/// The author's picture and line at the foot of the sidebar, in every HenryQW app; "Henry" is a link to henry.wang in the
/// site's cobalt (Evidence Blue in dark mode).
struct Signature: View {
    /// henry.wang's Decisive Cobalt, oklch(0.488 0.217 264.4); in dark mode its Evidence Blue, oklch(0.77 0.116 264.4).
    private static let cobalt = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x8F / 255, green: 0xB3 / 255, blue: 1, alpha: 1) // style-ok: the author link colour
            : NSColor(srgbRed: 0x1D / 255, green: 0x4E / 255, blue: 0xD8 / 255, alpha: 1) // style-ok: the author link colour
    }

    var body: some View {
        HStack(spacing: 8) {
            Bundle.main.image(forResource: "henry").map { Image(nsImage: $0).resizable().frame(width: 24, height: 24).clipShape(.circle) }
            Text("Made with [Henry](https://henry.wang) by AI 🤖.").font(.caption).lineLimit(1).fixedSize()
                .tint(Color(nsColor: Self.cobalt))
            Spacer(minLength: 0)
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: Radius.box).strokeBorder(.separator, lineWidth: 0.5))
        .padding(8)
    }
}

private extension View {
    /// The active window draws the toolbar background over the page from 5 pt left of the sidebar edge (macOS 27),
    /// a step at the corner (WIN-5). Without it, the page runs up under the title, as the sidebar does.
    @ViewBuilder func noToolbarBackground() -> some View {
        if #available(macOS 15, *) { toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { self }
    }
}
