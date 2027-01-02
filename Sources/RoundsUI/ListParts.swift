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
    @Environment(\.backgroundProminence) private var prominence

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
                    .frame(width: inset - CardLayout.chevron, alignment: .leading)
                content
                Spacer(minLength: 0)
            }
            .sectionLabel(prominence == .increased ? Color.white.opacity(0.85) : .quiet)
            .padding(.leading, CardLayout.chevron)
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
    public static let leading: CGFloat = 20, trailing = Space.md
    /// The mark of a row, or the chevron and the icon of the heading, up to the name.
    public static let gutter = FilledMark.large + Space.sm
    /// From the hover fill of a heading to its chevron, which is at the edge of the content.
    static let chevron = leading - fillInset
}

/// The heading of a card: an icon, the title and its count, with `note` under them and `columns` after them. `control` is
/// at the right side, outside the button that folds the card, so both work by themselves. In a settings form, a heading is
/// a row of its card with a title and a control only.
public struct CardHeading<Icon: View, Note: View, Columns: View, Control: View>: View {
    private let title: String
    private let count: Int?
    private let label: String
    private let titleWidth: CGFloat?
    private let folded: Bool?
    private let hovered: Bool
    private let selected: Bool
    @Environment(\.controlActiveState) private var windowState
    private let onHover: (Bool) -> Void
    private let toggle: () -> Void
    private let icon: Icon
    private let note: Note
    private let columns: Columns
    private let control: Control
    private let isFormRow: Bool
    private let line: String?
    private let mark: FilledMark?
    /// From the hover fill to the icon.
    private static var inset: CGFloat { CardLayout.chevron + Space.md }

    /// `label`: what VoiceOver says. `folded`: nil for a card that does not fold, which has no chevron.
    public init(_ title: String, count: Int?, label: String, titleWidth: CGFloat? = nil, folded: Bool?, hovered: Bool, selected: Bool = false,
                onHover: @escaping (Bool) -> Void, toggle: @escaping () -> Void, @ViewBuilder icon: () -> Icon, @ViewBuilder note: () -> Note,
                @ViewBuilder columns: () -> Columns, @ViewBuilder control: () -> Control = { EmptyView() }) {
        (self.title, self.count, self.label, self.titleWidth) = (title, count, label, titleWidth)
        (self.folded, self.hovered, self.selected, self.onHover, self.toggle) = (folded, hovered, selected, onHover, toggle)
        (self.icon, self.note, self.columns, self.control) = (icon(), note(), columns(), control())
        (isFormRow, line, mark) = (false, nil, nil)
    }

    /// The first row of a card in a settings form, which gives the insets. `line`: one grey line under the title, for a card that says its state.
    public init(_ title: String, line: String? = nil, mark: FilledMark? = nil, @ViewBuilder control: () -> Control = { EmptyView() }) where Icon == EmptyView, Note == EmptyView, Columns == EmptyView {
        (self.title, self.count, self.label, self.titleWidth) = (title, nil, title, nil)
        (self.folded, self.hovered, self.selected, self.onHover, self.toggle) = (nil, false, false, { _ in }, {})
        (self.icon, self.note, self.columns, self.control) = (EmptyView(), EmptyView(), EmptyView(), control())
        (self.isFormRow, self.line, self.mark) = (true, line, mark)
    }

    public var body: some View {
        if let line {
            HStack(spacing: Space.sm) {
                mark.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PageLayout.line) {
                    name()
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
        } else if isFormRow {
            // In a narrow window the control goes under the title.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.xs) {
                    name().fixedSize().accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    control
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    name().accessibilityAddTraits(.isHeader)
                    control
                }
            }
            .frame(minHeight: 20)
        } else {
            heading
        }
    }

    private func name(_ isAccented: Bool = false) -> some View {
        Text(title).font(.body.weight(.semibold)).tracking(0).foregroundStyle(isAccented ? Color.white : .primary) // style-ok: ends the tracking of the label
    }

    private var heading: some View {
        let isAccented = selected && windowState != .inactive
        return HStack(spacing: 0) {
            if let folded {
                FoldHeading(label: label, folded: folded, hovered: hovered && !selected, inset: Self.inset, alignment: .center, toggle: toggle) { content(isAccented) }
                    .onHover(perform: onHover)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                content(isAccented).sectionLabel(isAccented ? Color.white.opacity(0.85) : .quiet)
                    .padding(.leading, Self.inset)
                    .padding(.vertical, Space.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(selected ? [.isHeader, .isSelected] : .isHeader)
            }
            control.padding(.trailing, CardLayout.trailing - CardLayout.fillInset)
        }
        .rowFill(selected: selected, hovered: false, active: windowState != .inactive)
        .padding(CardLayout.fillInset)
    }

    private func content(_ isAccented: Bool) -> some View {
        HStack(spacing: 0) {
            icon.frame(width: CardLayout.leading + CardLayout.gutter - CardLayout.fillInset - Self.inset, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    name(isAccented)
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

extension View {
    /// The name of a menu for VoiceOver. A menu with a text label drops each name of its own (macOS 27), so a group has it.
    public func menuName(_ name: String) -> some View { accessibilityElement(children: .contain).accessibilityLabel(name) }
}

/// A line with the sign of its kind before it (docs/auto-git/design.md): a grey info mark, the orange circle of what the
/// user must do, or the red triangle of a failure.
public struct NoteLine: View {
    public enum Kind: Equatable, Sendable { case info, needsUser, failed }

    private let text: String
    private let kind: Kind
    private let font: Font

    public init(_ text: String, _ kind: Kind = .info, font: Font = .callout) { (self.text, self.kind, self.font) = (text, kind, font) }

    public var body: some View {
        let (symbol, base): (String, NSColor?) = switch kind {
        case .info: ("info.circle", nil)
        case .needsUser: ("exclamationmark.circle.fill", .systemOrange)
        case .failed: ("exclamationmark.triangle.fill", .systemRed)
        }
        Label {
            Text(text).foregroundStyle(base.map { AnyShapeStyle(Color.stateText($0)) } ?? AnyShapeStyle(.secondary))
        } icon: {
            Image(systemName: symbol).foregroundStyle(base.map { AnyShapeStyle(Color(nsColor: $0)) } ?? AnyShapeStyle(.secondary))
        }
        .font(font).fixedSize(horizontal: false, vertical: true).explanationWidth()
    }
}

/// A large number of a page with its name under it. `help`: what it counts, as a tooltip and for VoiceOver.
public struct PageNumber: View {
    private let value: String
    private let name: String
    private let help: String

    public init(_ value: String, _ name: String, help: String = "") { (self.value, self.name, self.help) = (value, name, help) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.weight(.semibold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name): \(value)")
        .help(help)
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
            .padding(.horizontal, PageLayout.margin + PageLayout.inset)
            .padding(.vertical, Space.sm)
            Divider()
        }
    }
}
