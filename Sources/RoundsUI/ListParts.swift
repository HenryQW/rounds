import SwiftUI

// The parts of a list page that Rounds and House Rules share (docs/auto-git/design.md).

/// A state mark: a white glyph (black on yellow) on the colour of its role. A quiet mark has no fill.
public struct FilledMark: View {
    public static let size: CGFloat = 22
    /// The size on a card, as a step of Auto Review.
    public nonisolated static let large: CGFloat = 28
    private let symbol: String
    private let base: NSColor?
    private let size: CGFloat
    @Environment(\.backgroundProminence) private var prominence

    /// `base`: a system colour; nil makes a quiet mark.
    public init(symbol: String, base: NSColor?, size: CGFloat = Self.size) {
        (self.symbol, self.base, self.size) = (symbol, base, size)
    }

    public var body: some View {
        let isLarge = size >= Self.large
        Image(systemName: symbol).frame(width: size, height: size)
            .font((isLarge ? Font.body : .caption).weight(.semibold))
            .foregroundStyle(base.map(Color.glyph) ?? (prominence == .increased ? .white : .quiet))
            .background(base.map(Color.tile) ?? .clear, in: .rect(cornerRadius: isLarge ? Radius.box : Radius.row))
    }
}

/// The heading of a section that folds, over the whole width: a chevron, then `content` as a section label.
public struct FoldHeading<Content: View>: View {
    private let label: String
    private let folded: Bool
    private let hovered: Bool
    private let inset: CGFloat
    private let alignment: VerticalAlignment
    private let toggle: () -> Void
    private let content: Content

    /// `label`: what VoiceOver says. `inset`: from the edge of the hover fill to `content`. `alignment`: of the chevron.
    public init(label: String, folded: Bool, hovered: Bool, inset: CGFloat, alignment: VerticalAlignment = .firstTextBaseline, toggle: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.label = label
        self.folded = folded
        self.hovered = hovered
        self.inset = inset
        self.alignment = alignment
        self.toggle = toggle
        self.content = content()
    }

    public var body: some View {
        Button(action: toggle) {
            HStack(alignment: alignment, spacing: 0) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(folded ? 0 : 90))
                    .frame(width: inset - Space.xs, alignment: .leading)
                content
                Spacer(minLength: 0)
            }
            .sectionLabel(Color.quiet)
            .padding(.leading, Space.xs)
            .padding(.vertical, Space.xxs)
            .hoverFill(hovered)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(folded ? "Show the rows" : "Hide the rows")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(folded ? "Folded" : "Unfolded")
        .accessibilityAddTraits(.isHeader)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAction { toggle() }
    }
}

/// The places in a card (`card()`), so that its heading and its rows are on the same edges.
public enum CardLayout {
    /// From the edge of the card to the hover fill of a heading or a row.
    public static let fillInset = Space.xxs
    /// From the edges of the card to its content.
    public static let leading = Space.sm, trailing = Space.xs
    /// The mark of a row, or the chevron and the icon of the heading, up to the name.
    public static let gutter = FilledMark.large + Space.sm
}

/// The heading of a card: an icon, the title and its count, with `note` under them and `columns` after them. `control` is
/// at the right side, outside the button that folds the card, so both work by themselves.
public struct CardHeading<Icon: View, Note: View, Columns: View, Control: View>: View {
    private let title: String
    private let count: Int?
    private let label: String
    private let titleWidth: CGFloat?
    private let folded: Bool?
    private let hovered: Bool
    private let onHover: (Bool) -> Void
    private let toggle: () -> Void
    private let icon: Icon
    private let note: Note
    private let columns: Columns
    private let control: Control
    /// From the hover fill to the icon.
    private static var inset: CGFloat { Space.lg }

    /// `label`: what VoiceOver says. `folded`: nil for a card that does not fold, which has no chevron.
    public init(_ title: String, count: Int?, label: String, titleWidth: CGFloat? = nil, folded: Bool?, hovered: Bool,
                onHover: @escaping (Bool) -> Void, toggle: @escaping () -> Void, @ViewBuilder icon: () -> Icon, @ViewBuilder note: () -> Note,
                @ViewBuilder columns: () -> Columns, @ViewBuilder control: () -> Control = { EmptyView() }) {
        (self.title, self.count, self.label, self.titleWidth) = (title, count, label, titleWidth)
        (self.folded, self.hovered, self.onHover, self.toggle) = (folded, hovered, onHover, toggle)
        (self.icon, self.note, self.columns, self.control) = (icon(), note(), columns(), control())
    }

    public var body: some View {
        HStack(spacing: 0) {
            if let folded {
                FoldHeading(label: label, folded: folded, hovered: hovered, inset: Self.inset, alignment: .center, toggle: toggle) { content }
                    .onHover(perform: onHover)
            } else {
                content.sectionLabel(Color.quiet)
                    .padding(.leading, Self.inset)
                    .padding(.vertical, Space.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isHeader)
            }
            control.padding(.trailing, CardLayout.trailing - CardLayout.fillInset)
        }
        .padding(CardLayout.fillInset)
    }

    private var content: some View {
        HStack(spacing: 0) {
            icon.frame(width: CardLayout.leading + CardLayout.gutter - CardLayout.fillInset - Self.inset, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.body.weight(.semibold)).tracking(0).foregroundStyle(Color.primary) // style-ok: ends the tracking of the label
                    if let count { Text("\(count)").monospacedDigit() }
                }
                note
            }
            .frame(width: titleWidth, alignment: .leading)
            columns
        }
        .frame(minHeight: 22)
    }
}

/// The first row of a card in a settings form: what the card is, or its state now in words, and at the right the control for it.
public struct CardHeadingRow<Control: View>: View {
    private let title: String
    private let line: String
    private let mark: FilledMark?
    private let control: Control

    public init(_ title: String, _ line: String, mark: FilledMark? = nil, @ViewBuilder control: () -> Control) {
        (self.title, self.line, self.mark, self.control) = (title, line, mark, control())
    }

    public var body: some View {
        HStack(spacing: Space.sm) {
            mark.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(line).font(.callout).foregroundStyle(.secondary).explanationWidth()
            }
            .fixedSize(horizontal: false, vertical: true)
            // The text takes the width that the control leaves.
            .layoutPriority(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            control.fixedSize()
        }
        .padding(.vertical, mark == nil ? 0 : Space.xxs)
    }
}

extension View {
    /// The name of a menu for VoiceOver. A menu with a text label drops each name of its own (macOS 27), so a group has it.
    public func menuName(_ name: String) -> some View { accessibilityElement(children: .contain).accessibilityLabel(name) }
}

/// A note under or in a card: a grey info mark, or the orange mark of what needs the user.
public struct NoteLine: View {
    private let text: String
    private let needsUser: Bool
    private let symbol: String

    public init(_ text: String, needsUser: Bool = false, symbol: String? = nil) {
        (self.text, self.needsUser) = (text, needsUser)
        self.symbol = symbol ?? (needsUser ? "exclamationmark.circle.fill" : "info.circle")
    }

    public var body: some View {
        Label {
            Text(text).foregroundStyle(needsUser ? AnyShapeStyle(Color.stateText(.systemOrange)) : AnyShapeStyle(.secondary))
        } icon: {
            Image(systemName: symbol).foregroundStyle(needsUser ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true).explanationWidth()
    }
}

/// An error over a list: a red mark and selectable text (GEN-3).
public struct ErrorLine: View {
    private let text: String

    public init(text: String) { self.text = text }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Error")
                Text(text).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
        }
    }
}
