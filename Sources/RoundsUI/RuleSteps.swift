import AppKit
import SwiftUI

/// One step of a rule on its settings page: its name, and where a PR that it stops goes.
public struct RuleStep: Equatable, Sendable {
    /// One colour for each meaning, the same on each page (docs/auto-git/design.md).
    public enum Role: Sendable { case start, check, waits, skipped, needsYou, failed, done, merged }

    /// A tile with its meaning.
    public struct Part: Equatable, Sendable {
        public var symbol: String
        public var role: Role
        public var title: String
        /// What an outcome means, for the tooltip and VoiceOver.
        public var phrase: String
        public var isOff: Bool

        public init(_ symbol: String, _ role: Role, _ title: String, phrase: String = "", isOff: Bool = false) {
            (self.symbol, self.role, self.title, self.phrase, self.isOff) = (symbol, role, title, phrase, isOff)
        }
    }

    public struct Outcome: Equatable, Sendable {
        public var part: Part
        /// The short text on the page.
        public var text: String
        /// Every reason, for the tooltip and VoiceOver.
        public var reasons: [String]

        public init(_ part: Part, _ text: String, reasons: [String]) { (self.part, self.text, self.reasons) = (part, text, reasons) }

        public var phrase: String { "\(part.title): \(reasons.joined(separator: ", ")). \(part.phrase)" }
    }

    public var part: Part
    public var outcomes: [Outcome]

    public init(_ part: Part, _ outcomes: [Outcome]) { (self.part, self.outcomes) = (part, outcomes) }
}

/// A step with its settings (`RuleRow`), its outcomes, and the line to `next`.
public struct RuleStepView<Rows: View>: View {
    private let step: RuleStep
    private let next: RuleStep?
    private let rows: Rows

    public init(_ step: RuleStep, next: RuleStep?, @ViewBuilder rows: () -> Rows) { (self.step, self.next, self.rows) = (step, next, rows()) }

    public var body: some View {
        RuleStepLayout {
            RuleTile(part: step.part, size: RuleStepLayout.tile).layoutValue(key: RuleSlot.self, value: .tile).accessibilityHidden(true)
            Text(step.part.title).fontWeight(.semibold).layoutValue(key: RuleSlot.self, value: .name).accessibilityAddTraits(.isHeader)
            rows
            if !step.outcomes.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Space.md) { outcomes(arrowAtEach: false) }
                    VStack(alignment: .leading, spacing: 2) { outcomes(arrowAtEach: true) }
                }
                .layoutValue(key: RuleSlot.self, value: .outcomes)
            }
        }
        // A form draws a checkbox as a labelled row, so the row style of a wide card would put its box after its name.
        .labeledContentStyle(.automatic)
        .padding(.bottom, next == nil ? 0 : Space.sm)
        .background(alignment: .topLeading) {
            if let next {
                GeometryReader { g in
                    let x = RuleStepLayout.tile / 2, color = next.part.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(next.part.role.fill)
                    RuleArrow([CGPoint(x: x, y: RuleStepLayout.tile), CGPoint(x: x, y: g.size.height - 2)], color, dashed: next.part.isOff)
                }
                .accessibilityHidden(true)
            }
        }
        .backgroundPreferenceValue(RuleWays.self) { ways in
            if ways.contains(where: { $0.part != nil }) { GeometryReader { branches(ways, $0) }.accessibilityHidden(true) }
        }
        .accessibilityElement(children: .contain)
    }

    /// The line from the step to each row that has a way, in colour to the last row that is on and then grey to the outcomes.
    private func branches(_ ways: [RuleWay], _ g: GeometryProxy) -> some View {
        let x = RuleStepLayout.tile / 2, top = CGPoint(x: x, y: RuleStepLayout.tile)
        // The middle of the first line of a name, or of the tile of an outcome.
        func at(_ way: RuleWay) -> CGPoint { CGPoint(x: x, y: g[way.bounds].minY + (way.part == nil ? 10 : 8)) }
        let rows = ways.filter { $0.part != nil }, on = rows.last { $0.part?.isOff == false }, end = at(ways.last!)
        return ZStack {
            if let on {
                RuleArrow([at(on), end], RuleStep.Role.skipped.fill, hasHead: false)
                RuleArrow([top, at(on)], (on.part?.role == .waits ? .waits : step.part.role).fill, hasHead: false)
            } else {
                RuleArrow([top, end], .secondary, dashed: true, hasHead: false)
            }
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i], from = at(row), part = row.part!
                RuleArrow([from, CGPoint(x: g[row.bounds].minX - 4, y: from.y)], part.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(part.role.fill), dashed: part.isOff)
            }
        }
    }

    private func outcomes(arrowAtEach: Bool) -> some View {
        ForEach(step.outcomes.indices, id: \.self) { i in
            let outcome = step.outcomes[i]
            HStack(alignment: .top, spacing: 6) {
                RuleTile(part: outcome.part, size: 20)
                Text("\(Text(outcome.part.title).fontWeight(.semibold).foregroundStyle(outcome.part.role.text)) \(outcome.text)")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }
            .background(alignment: .topLeading) {
                if i == 0 || arrowAtEach {
                    let start = RuleStepLayout.tile / 2 - RuleStepLayout.indent
                    RuleArrow([CGPoint(x: start, y: 10), CGPoint(x: -2, y: 10)], outcome.part.role.fill)
                }
            }
            .anchorPreference(key: RuleWays.self, value: .bounds) { i == 0 || arrowAtEach ? [RuleWay(part: nil, bounds: $0)] : [] }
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
    private let dot: Color?
    private let way: RuleStep.Part?
    private let content: Content

    /// `way`: the line of the step has an arrow to this row, in the colour of the part.
    public init(_ name: String, dot: Color? = nil, way: RuleStep.Part? = nil, @ViewBuilder content: () -> Content) {
        (self.name, self.dot, self.way, self.content) = (name, dot, way, content())
    }

    public var body: some View {
        // The control has the name as its label.
        DotText(name, dot)
            // The name of an owner or a repository can be long, and the height of the row does not count it.
            .lineLimit(way == nil ? nil : 2).truncationMode(.middle).help(way == nil ? "" : name)
            .anchorPreference(key: RuleWays.self, value: .bounds) { bounds in way.map { [RuleWay(part: $0, bounds: bounds)] } ?? [] }
            .layoutValue(key: RuleSlot.self, value: .label).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Space.xxs) { content }.layoutValue(key: RuleSlot.self, value: .field)
    }
}

public struct DotText: View {
    private let text: String
    private let dot: Color?

    public init(_ text: String, _ dot: Color?) { (self.text, self.dot) = (text, dot) }

    public var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(text)
        }
    }
}

/// An arrow from the line of a step: to a row, or to an outcome when `part` is nil.
private struct RuleWay {
    let part: RuleStep.Part?
    let bounds: Anchor<CGRect>
}

private struct RuleWays: PreferenceKey {
    static let defaultValue: [RuleWay] = []
    static func reduce(value: inout [RuleWay], nextValue: () -> [RuleWay]) { value += nextValue() }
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

extension RuleStep.Role {
    private var base: NSColor {
        switch self {
        case .start: .systemBlue
        case .check: .systemIndigo
        case .waits: .systemYellow
        case .skipped: .systemGray
        case .needsYou: .systemOrange
        case .failed: .systemRed
        case .done: .systemGreen
        case .merged: .systemPurple
        }
    }

    /// The fill of a tile and its lines.
    public var fill: Color { Color.tile(base) }

    /// Yellow is too light for a white glyph.
    var glyph: Color { self == .waits ? Color(nsColor: .black).opacity(0.85) : .white }

    var text: AnyShapeStyle {
        switch self {
        case .skipped: AnyShapeStyle(.primary)
        case .waits: AnyShapeStyle(Color.readable(base, light: 0.58, dark: 0.10))
        default: AnyShapeStyle(Color.readable(base))
        }
    }
}

/// A glyph on the colour of its role. A part that is off has no fill, a dashed line and a grey glyph.
public struct RuleTile: View {
    private let part: RuleStep.Part
    private let size: CGFloat

    public init(part: RuleStep.Part, size: CGFloat) { (self.part, self.size) = (part, size) }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 26 ? Radius.box : Radius.row)
        Image(systemName: part.symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(part.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(part.role.glyph))
            .frame(width: size, height: size)
            .background(part.isOff ? AnyShapeStyle(.clear) : AnyShapeStyle(part.role.fill), in: shape)
            .overlay { if part.isOff { shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) } }
    }
}

/// A line through points with an arrowhead at its last point.
public struct RuleArrow: View {
    private let points: [CGPoint]
    private let color: AnyShapeStyle
    private let dashed: Bool
    private let hasHead: Bool
    private static let headLength: CGFloat = 10, headWidth: CGFloat = 12

    public init(_ points: [CGPoint], _ color: some ShapeStyle, dashed: Bool = false, hasHead: Bool = true) {
        (self.points, self.color, self.dashed, self.hasHead) = (points, AnyShapeStyle(color), dashed, hasHead)
    }

    public var body: some View {
        let tip = points[points.count - 1], from = points[points.count - 2]
        let long = hypot(tip.x - from.x, tip.y - from.y)
        let u = CGPoint(x: (tip.x - from.x) / long, y: (tip.y - from.y) / long)
        let neck = CGPoint(x: tip.x - u.x * Self.headLength, y: tip.y - u.y * Self.headLength)
        ZStack {
            Path { p in p.addLines(points.dropLast() + [hasHead ? neck : tip]) }
                .stroke(color, style: StrokeStyle(lineWidth: dashed ? 1.5 : 3, lineCap: dashed ? .butt : .round, lineJoin: .round, dash: dashed ? [3, 3] : []))
            if hasHead {
                Path { p in
                    let w = Self.headWidth / 2
                    p.addLines([tip, CGPoint(x: neck.x - u.y * w, y: neck.y + u.x * w), CGPoint(x: neck.x + u.y * w, y: neck.y - u.x * w)])
                    p.closeSubpath()
                }
                .fill(color)
            }
        }
    }
}
