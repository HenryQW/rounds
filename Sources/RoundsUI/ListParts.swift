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
