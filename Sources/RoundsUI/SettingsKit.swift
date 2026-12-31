import SwiftUI

extension View {
    /// The label column of every Settings page: one maximum width, so labels and controls read as two columns.
    public func labelColumn() -> some View { frame(maxWidth: 240, alignment: .leading) }
}

/// A setting's name and, under it in the secondary colour, what it does (spec 5.4). In the label column (`column`), one
/// maximum width on every row keeps the labels one column and the controls another.
@MainActor public func described(_ title: String, _ explanation: String, column: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(explanation).font(.callout).foregroundStyle(.secondary)
    }
    .frame(maxWidth: column ? 240 : .infinity, alignment: .leading)
}

/// The title of a page and one line on what the page is for (spec 5.4).
public struct PageHeading: View {
    private let title: String
    private let summary: String

    public init(_ title: String, _ summary: String) { (self.title, self.summary) = (title, summary) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 20, weight: .semibold)).tracking(-0.4).foregroundStyle(.primary) // style-ok: the page title (spec 5.4)
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One settings page (spec 5.4): a grouped form under the page title and one line on what the page is for.
/// Every page uses it, so the pages of Rounds and of House Rules look the same.
public struct SettingsPageForm<Content: View>: View {
    private let title: String
    private let summary: String
    private let content: Content

    public init(_ title: String, _ summary: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.content = content()
    }

    public var body: some View {
        Form {
            Section {} header: { PageHeading(title, summary) }
            content
        }
        .formStyle(.grouped)
        // Labels and values are not text to copy; a grouped Form makes LabeledContent values selectable, and the
        // selection would stay highlighted after a click elsewhere.
        .textSelection(.disabled)
    }
}
