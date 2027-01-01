import SwiftUI

private struct TabbedPageKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The page is a tab: `PageTabs` shows the title over it, so the page shows only its line on what it is for.
    public var isTab: Bool {
        get { self[TabbedPageKey.self] }
        set { self[TabbedPageKey.self] = newValue }
    }
}

/// One tab of a page.
public struct PageTab<ID: Hashable>: Identifiable {
    public let id: ID
    let title: String

    /// - Parameter isOn: the state of a tab with a switch, as a word in the tab, so it shows from each tab of the page.
    public init(_ id: ID, _ title: String, isOn: Bool? = nil) {
        self.id = id
        self.title = title + (isOn.map { $0 ? ": On" : ": Off" } ?? "")
        hasState = isOn != nil
    }

    let hasState: Bool
}

/// The title of a page with tabs and its tabs, which stay at the top while the page scrolls (spec 5.4).
public struct PageTabs<ID: Hashable>: View {
    /// Of the segmented control and of the pop-up menu, so a window that gets narrower moves nothing. Two lines of states fit.
    private static var height: CGFloat { 26 }
    private let title: String
    private let tabs: [PageTab<ID>]
    @Binding private var selection: ID
    private let line: String?

    /// - Parameter line: what is true for each tab, in one line under the title.
    public init(_ title: String, _ tabs: [PageTab<ID>], selection: Binding<ID>, line: String? = nil) {
        (self.title, self.tabs, _selection, self.line) = (title, tabs, selection, line)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            VStack(alignment: .leading, spacing: 2) {
                PageTitle(title)
                if let line {
                    // A limit, because the window asks for the height at the least width: with many lines, the page is higher than the window.
                    Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(line)
                }
            }
            if tabs.count > 1 {
                // A pop-up menu takes the place of tabs that do not fit, with the states of the other tabs beside it.
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.segmented).fixedSize()
                    HStack(spacing: Space.sm) {
                        picker.pickerStyle(.menu).fixedSize()
                        ForEach(Array(stride(from: 0, to: states.count, by: 2)), id: \.self) {
                            Text(states[$0..<min($0 + 2, states.count)].joined(separator: "\n"))
                                .font(.caption).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
                .frame(height: Self.height)
            }
        }
        .padding(EdgeInsets(top: PageLayout.margin, leading: PageLayout.margin + PageLayout.inset, bottom: PageLayout.tabs, trailing: PageLayout.margin + PageLayout.inset))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The states of the tabs that do not show.
    private var states: [String] { tabs.filter { $0.hasState && $0.id != selection }.map(\.title) }

    private var picker: some View {
        Picker("\(title) tabs", selection: $selection) { ForEach(tabs) { Text($0.title).tag($0.id) } }.labelsHidden()
    }
}
