import AppKit
import SwiftUI

private struct RowTitleKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// The name of the sidebar row of a page with tabs. It is the title of the page, because the tab has the name of the page.
    public var rowTitle: String? {
        get { self[RowTitleKey.self] }
        set { self[RowTitleKey.self] = newValue }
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
    }
}

/// The tabs of a page, in the window toolbar, which gives the glass (spec 5.4). `isMenu`: a pop-up menu, for a narrow window.
public struct PageTabs<ID: Hashable>: View {
    private let title: String
    private let tabs: [PageTab<ID>]
    @Binding private var selection: ID
    private let isMenu: Bool

    public init(_ title: String, _ tabs: [PageTab<ID>], selection: Binding<ID>, isMenu: Bool = false) {
        (self.title, self.tabs, _selection, self.isMenu) = (title, tabs, selection, isMenu)
    }

    public var body: some View {
        if isMenu {
            Picker("\(title) tabs", selection: $selection) { ForEach(tabs) { Text($0.title).tag($0.id) } }
                .pickerStyle(.menu).labelsHidden().fixedSize()
        } else {
            TabsControl(name: "\(title) tabs", titles: tabs.map(\.title), selection: Binding(
                get: { tabs.firstIndex { $0.id == selection } ?? -1 }, set: { selection = tabs[$0].id }))
                .fixedSize()
        }
    }
}

/// The control of `.pickerStyle(.tabs)`. That style makes all tabs as wide as the widest one, and the toolbar has no room for it.
private struct TabsControl: NSViewRepresentable {
    let name: String
    let titles: [String]
    @Binding var selection: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.role = .tabs
        control.trackingMode = .selectOne
        control.segmentDistribution = .fit
        control.controlSize = .large
        control.target = context.coordinator
        control.action = #selector(Coordinator.select)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.setAccessibilityLabel(name)
        if control.segmentCount != titles.count { control.segmentCount = titles.count }
        for (i, title) in titles.enumerated() where control.label(forSegment: i) != title { control.setLabel(title, forSegment: i) }
        if control.selectedSegment != selection { control.selectedSegment = selection }
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Int>?
        @objc func select(_ control: NSSegmentedControl) { selection?.wrappedValue = control.selectedSegment }
    }
}
