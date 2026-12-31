import SwiftUI

/// One step of a rule on its settings page: the page is the rule, so the step holds its own settings and says where a PR
/// that it stops goes.
public struct RuleStep: Equatable, Sendable {
    public struct Outcome: Equatable, Sendable {
        /// The glyph, the colour and the name, as in a flow chart.
        public var part: FlowChart.Part
        /// The short text on the page.
        public var text: String
        /// Every reason, for the tooltip and VoiceOver.
        public var reasons: [String]

        public init(_ part: FlowChart.Part, _ text: String, reasons: [String]) { (self.part, self.text, self.reasons) = (part, text, reasons) }

        public var phrase: String { "\(part.title): \(reasons.joined(separator: ", ")). \(part.phrase)" }
    }

    public var part: FlowChart.Part
    public var outcomes: [Outcome]

    public init(_ part: FlowChart.Part, _ outcomes: [Outcome]) { (self.part, self.outcomes) = (part, outcomes) }
}

/// A step with its settings (`RuleRow`), its outcomes, and the line to `next`.
public struct RuleStepView<Rows: View>: View {
    private let step: RuleStep
    private let next: RuleStep?
    private let rows: Rows

    public init(_ step: RuleStep, next: RuleStep?, @ViewBuilder rows: () -> Rows) { (self.step, self.next, self.rows) = (step, next, rows()) }

    public var body: some View {
        RuleStepLayout {
            FlowTile(part: step.part, size: RuleStepLayout.tile).layoutValue(key: RuleSlot.self, value: .tile).accessibilityHidden(true)
            Text(step.part.title).fontWeight(.semibold).layoutValue(key: RuleSlot.self, value: .name).accessibilityAddTraits(.isHeader)
            rows
            if !step.outcomes.isEmpty {
                // On one line when they fit.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Space.md) { outcomes(arrowAtEach: false) }
                    VStack(alignment: .leading, spacing: 2) { outcomes(arrowAtEach: true) }
                }
                .layoutValue(key: RuleSlot.self, value: .outcomes)
            }
        }
        .padding(.bottom, next == nil ? 0 : Space.sm)
        .background(alignment: .topLeading) {
            if let next {
                GeometryReader { g in
                    let x = RuleStepLayout.tile / 2, color = next.part.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(next.part.role.fill)
                    FlowArrow([CGPoint(x: x, y: RuleStepLayout.tile), CGPoint(x: x, y: g.size.height - 2)], color, dashed: next.part.isOff)
                }
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func outcomes(arrowAtEach: Bool) -> some View {
        ForEach(step.outcomes.indices, id: \.self) { i in
            let outcome = step.outcomes[i]
            HStack(alignment: .top, spacing: 6) {
                FlowTile(part: outcome.part, size: 20)
                Text("\(Text(outcome.part.title).fontWeight(.semibold).foregroundStyle(outcome.part.role.text)) \(outcome.text)")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }
            .background(alignment: .topLeading) {
                if i == 0 || arrowAtEach {
                    let start = RuleStepLayout.tile / 2 - RuleStepLayout.indent
                    FlowArrow([CGPoint(x: start, y: 10), CGPoint(x: -2, y: 10)], outcome.part.role.fill)
                }
            }
            .help(outcome.phrase)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(outcome.phrase)
            .accessibilityAddTraits(.isStaticText)
        }
    }
}

/// A setting of a step: its name, and its control with the texts under it.
public struct RuleRow<Content: View>: View {
    private let name: String
    private let content: Content

    public init(_ name: String, @ViewBuilder content: () -> Content) { (self.name, self.content) = (name, content()) }

    public var body: some View {
        // The control has the name as its label.
        Text(name).layoutValue(key: RuleSlot.self, value: .label).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Space.xxs) { content }.layoutValue(key: RuleSlot.self, value: .field)
    }
}

private enum RuleSlot: LayoutValueKey {
    case tile, name, label, field, outcomes
    static let defaultValue = RuleSlot.field
}

/// The names beside the fields, or above them in a narrow window. It decides from the proposed width only, so no width is
/// in the state and the size cannot loop.
private struct RuleStepLayout: Layout {
    static let tile: CGFloat = 28, indent: CGFloat = 40
    private static let name: CGFloat = 52, label: CGFloat = 98, gap: CGFloat = 6, line: CGFloat = 24, narrow: CGFloat = 480

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: Self.narrow, height: 0)).width
        // An endless width asks for the largest size.
        guard width.isFinite else { return CGSize(width: width, height: arrange(Self.narrow, subviews) { _, _, _ in }) }
        return CGSize(width: width, height: arrange(width, subviews) { _, _, _ in })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(bounds.width, subviews) { view, at, width in
            view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: ProposedViewSize(width: width, height: nil))
        }
    }

    /// Gives each view its place and its width, and returns the height.
    private func arrange(_ width: CGFloat, _ subviews: Subviews, place: (LayoutSubview, CGPoint, CGFloat) -> Void) -> CGFloat {
        let isWide = width >= Self.narrow
        let labels = isWide ? Self.indent + Self.name + 8 : Self.indent
        let fields = isWide ? labels + Self.label + 8 : Self.indent
        var y: CGFloat = 2, end = Self.tile
        for view in subviews {
            let slot = view[RuleSlot.self]
            let x = switch slot {
            case .tile: 0.0
            case .name, .outcomes: Self.indent
            case .label: labels
            case .field: fields
            }
            let room = slot == .name || slot == .label ? (isWide ? (slot == .name ? Self.name : Self.label) : width - x) : width - x
            let height = view.sizeThatFits(ProposedViewSize(width: max(room, 0), height: nil)).height
            // The first line of a field is as high as a control, and its name is at the middle of it.
            let middle = max((Self.line - height) / 2, 0)
            switch slot {
            case .tile: place(view, .zero, Self.tile)
            case .name:
                place(view, CGPoint(x: x, y: y + middle), room)
                if !isWide { y += Self.line + Self.gap / 2 }
            case .label:
                place(view, CGPoint(x: x, y: y + middle), room)
                if !isWide { y += max(Self.line, height) }
            case .field:
                place(view, CGPoint(x: x, y: y + middle), room)
                y += max(Self.line, height)
                end = y
                y += Self.gap
            case .outcomes:
                place(view, CGPoint(x: x, y: end + 4), room)
                end += 4 + height
            }
        }
        return end
    }
}
