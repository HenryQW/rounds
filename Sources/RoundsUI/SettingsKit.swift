import AppKit
import SwiftUI

extension View {
    /// The label column of every Settings page: one maximum width, so labels and controls read as two columns.
    public func labelColumn() -> some View { frame(maxWidth: 240, alignment: .leading) }

    /// The longest line of an explanation, so it stays easy to read in a wide card.
    public func explanationWidth() -> some View { frame(maxWidth: 560, alignment: .leading) }
}

/// A setting's name and, under it in the secondary colour, what it does (spec 5.4). In the label column (`column`), one
/// maximum width on every row keeps the labels one column and the controls another.
@MainActor public func described(_ title: String, _ explanation: String, column: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(explanation).font(.callout).foregroundStyle(.secondary).explanationWidth()
    }
    .frame(maxWidth: column ? 240 : .infinity, alignment: .leading)
}

/// The width of a page in a large window, where each page starts at the left edge.
public enum PageLayout {
    /// The widest that the system draws a grouped form (macOS 27, measured): cards of 704 pt and the margins of the page.
    public static let form: CGFloat = 744
    /// The card of a page with a rule, a chart or name fields.
    static let wideCard: CGFloat = 960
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

/// The title of a page and one line on what the page is for (spec 5.4). A tab has the line only.
public struct PageHeading: View {
    @Environment(\.isTab) private var isTab
    private let title: String
    private let summary: String
    private let full: String?

    /// - Parameter full: the help and VoiceOver text of a `summary` that is shortened.
    public init(_ title: String, _ summary: String, full: String? = nil) { (self.title, self.summary, self.full) = (title, summary, full) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !isTab { PageTitle(title) }
            let line = Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let full { line.help(full).accessibilityLabel(full) } else { line }
        }
    }
}

/// One settings page (spec 5.4): a grouped form under the page title and one line on what the page is for.
/// Every page uses it, so the pages of Rounds and of House Rules look the same and start at the same left edge.
public struct SettingsPageForm<Content: View>: View {
    private let title: String
    private let summary: String
    private let isWide: Bool
    private let content: Content

    /// - Parameter isWide: the card grows with the window (`WideFormStyle`), for a page with a rule, a chart or name fields.
    public init(_ title: String, _ summary: String, isWide: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.isWide = isWide
        self.content = content()
    }

    public var body: some View {
        if isWide {
            form.formStyle(WideFormStyle())
        } else {
            // The native form stops at its widest and then centres itself. The free width as a trailing margin keeps it at
            // the left, with the scroll bar at the edge of the window.
            GeometryReader { page in
                form.formStyle(.grouped)
                    .contentMargins(.trailing, max(0, page.size.width - PageLayout.form), for: .scrollContent)
            }
        }
    }

    private var form: some View {
        Form {
            Section {} header: { PageHeading(title, summary) }
            content
        }
        // Labels and values are not text to copy; a grouped Form makes LabeledContent values selectable, and the
        // selection would stay highlighted after a click elsewhere.
        .textSelection(.disabled)
    }
}

/// The look of the native grouped form with a card that grows to 960 pt: the native one cannot get wider. The distances are
/// the insets of the native form.
struct WideFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sections: configuration.content) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        if !section.header.isEmpty {
                            section.header.font(.headline).padding(.horizontal, 10).padding(.top, section.content.isEmpty ? 0 : 20)
                                // The heading of the page has no rows: 20 pt to the first card, with the 10 pt between cards.
                                .padding(.bottom, section.content.isEmpty ? 10 : 2)
                        }
                        if !section.content.isEmpty { rows(section.content) }
                        if !section.footer.isEmpty {
                            section.footer.font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 10)
                        }
                    }
                }
            }
            .background(FocusScroll())
            .frame(maxWidth: PageLayout.wideCard, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(WideRowToggle())
        .labeledContentStyle(WideRowContent())
    }

    private func rows(_ rows: SubviewsCollection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                if row.id != rows.first?.id { Divider().opacity(0.6) }
                row.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9).accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, 10)
        .card()
    }
}

/// The name at the left and the value at the right edge, as in the native form.
private struct WideRowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            // VoiceOver reads the name and its explanation, and then the value.
            configuration.label.accessibilitySortPriority(1)
            Spacer(minLength: 8)
            configuration.content.foregroundStyle(.secondary)
        }
    }
}

/// The name at the left and a small switch at the right edge, as in the native form.
private struct WideRowToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label
            Spacer(minLength: 8)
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
