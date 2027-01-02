import AppKit
import SwiftUI

/// The layout of every page of the Rounds window (DESIGN.md, Layout): one left edge, one width and one set of gaps. A page has
/// no value of its own; `PageLayoutTests` measures each page of the sidebar.
public enum PageLayout {
    /// Round the page.
    public static let margin: CGFloat = 28
    /// The widest card. Each page starts at the left and grows to it.
    public static let card: CGFloat = 960
    /// From the edge of a card to its content: the edge of each title and label at the left, and of each control at the right.
    public static let inset = CardLayout.leading
    /// Above and below each row of a card, and between two cards.
    public static let row = Space.md, cards = Space.lg
    /// Over the header of a group, and from the header to its card.
    public static let group = Space.xl, header = Space.sm
    /// From the heading of the page to its first card.
    public static let heading = Space.lg
    /// From a name to its line, and from a field to its help line: always less than `field`, so a line is near its own field.
    public static let line = Space.xxs, help = Space.xs
    /// Between two settings of a step, and between two steps.
    public static let field = Space.md, step = Space.lg
    /// Above and below a row of a list: less than `row`, because a list has many rows.
    public static let listRow = Space.sm
}

extension View {
    /// The label column of a row with a field that grows, so the fields start on one edge.
    public func labelColumn() -> some View { frame(maxWidth: 240, alignment: .leading) }

    /// The longest line of an explanation, so it stays easy to read in a wide card.
    public func explanationWidth() -> some View { frame(maxWidth: 560, alignment: .leading) }

    /// A row of a card with many rows has the gaps of a list, not of a form.
    public func listRow() -> some View { padding(.vertical, PageLayout.listRow - PageLayout.row) }

    /// A field for a number of up to four digits, before its unit and its stepper.
    public func numberField() -> some View {
        textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing).monospacedDigit().foregroundStyle(.primary).frame(width: 48)
    }

    /// The width of a page, with its margins: at the left of the window, and not wider than `PageLayout.card`. The caller
    /// gives the margins, so that hover fills can go into them. `changed`: the width, which has no scroll bar in it.
    public func pageColumn(changed: @escaping (CGFloat) -> Void = { _ in }) -> some View {
        // Without a minimum, a page cannot get narrower than its columns.
        frame(minWidth: 0, maxWidth: PageLayout.card + 2 * PageLayout.margin, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.width, action: changed)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A setting's name and, under it in the secondary colour, what it does (spec 5.4).
@MainActor public func described(_ title: String, _ explanation: String) -> some View {
    VStack(alignment: .leading, spacing: PageLayout.line) {
        Text(title)
        Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).explanationWidth()
    }
}

/// The title of a page (spec 5.4).
struct PageTitle: View {
    private let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 20, weight: .semibold)).tracking(-0.4).foregroundStyle(.primary) // style-ok: the page title (spec 5.4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The title of a page and one line on what the page is for (spec 5.4).
public struct PageHeading: View {
    @Environment(\.rowTitle) private var rowTitle
    private let title: String
    private let summary: String
    private let full: String?

    /// - Parameter full: the help and VoiceOver text of a `summary` that is shortened.
    public init(_ title: String, _ summary: String, full: String? = nil) { (self.title, self.summary, self.full) = (title, summary, full) }

    public var body: some View {
        VStack(alignment: .leading, spacing: PageLayout.line) {
            PageTitle(rowTitle ?? title)
            let line = Text(summary.isEmpty ? " " : summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let full { line.help(full).accessibilityLabel(full) } else { line.accessibilityHidden(summary.isEmpty) }
        }
    }
}

/// The heading over a page that is not a form: a list, or a page with no data. It is at the place of the heading of a form.
public struct PageTop: View {
    private let heading: PageHeading

    public init(_ title: String, _ summary: String) { heading = PageHeading(title, summary) }

    public var body: some View {
        heading.padding(.horizontal, PageLayout.margin + PageLayout.inset).padding(.top, PageLayout.margin)
            .padding(.bottom, PageLayout.heading).pageColumn()
    }
}

/// One settings page (spec 5.4): cards under the page title and one line on what the page is for.
/// Every page uses it, so the pages of Rounds and of Automation look the same.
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
        .formStyle(PageFormStyle())
        // Labels and values are not text to copy.
        .textSelection(.disabled)
    }
}

/// The look of the native grouped form with the distances of `PageLayout`: the native one cannot get wider than 704 pt.
struct PageFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PageLayout.cards) {
                ForEach(sections: configuration.content) { section in
                    // The heading of the page is a header with no rows.
                    let isHeading = section.content.isEmpty
                    VStack(alignment: .leading, spacing: PageLayout.header) {
                        if !section.header.isEmpty {
                            section.header.font(.headline).padding(.horizontal, PageLayout.inset)
                                .padding(.top, isHeading ? 0 : PageLayout.group - PageLayout.cards)
                                .padding(.bottom, isHeading ? PageLayout.heading - PageLayout.cards : 0)
                        }
                        if !section.content.isEmpty { rows(section.content) }
                        if !section.footer.isEmpty {
                            section.footer.font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, PageLayout.inset)
                        }
                    }
                }
            }
            .background(FocusScroll())
            .padding(PageLayout.margin)
            .pageColumn()
        }
        .toggleStyle(PageRowToggle())
        .labeledContentStyle(PageRowContent())
    }

    private func rows(_ rows: SubviewsCollection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                if row.id != rows.first?.id { Divider().opacity(0.6) }
                row.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, PageLayout.row).accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, PageLayout.inset)
        .card()
    }
}

/// The name at the left and the value at the right edge, as in the native form. The value is in the middle of the name and
/// its explanation, as the control of a `CardHeading`.
private struct PageRowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            // VoiceOver reads the name and its explanation, and then the value.
            configuration.label.accessibilitySortPriority(1)
            Spacer(minLength: Space.md)
            configuration.content.foregroundStyle(.secondary)
        }
    }
}

/// The name at the left and a small switch at the right edge, in the middle as in `PageRowContent`.
private struct PageRowToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            // The switch has the same label, so VoiceOver reads it one time.
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: Space.md)
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch).labelsHidden().controlSize(.mini)
        }
    }
}

/// Scrolls its page to the control that gets the keyboard focus. The native form does this, and a scroll view does not.
private struct FocusScroll: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FocusScrollView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

private final class FocusScrollView: NSView {
    private var focus: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // After the change, because a text field gives its editor a place only then.
        focus = window?.observe(\.firstResponder) { [weak self] _, _ in
            RunLoop.main.perform { MainActor.assumeIsolated { self?.showFocus() } }
        }
    }

    private func showFocus() {
        guard let page = enclosingScrollView?.documentView, let editor = window?.firstResponder as? NSView else { return }
        let control = (editor as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? editor
        // The page itself can have the focus, and it must not scroll then.
        guard control !== page, control.isDescendant(of: page) else { return }
        control.scrollToVisible(control.bounds.insetBy(dx: 0, dy: -Space.lg))
    }
}
