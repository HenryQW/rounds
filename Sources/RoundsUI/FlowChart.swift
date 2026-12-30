import AppKit
import Observation
import SwiftUI

/// What a rule does, as parts that `FlowChartView` draws: who or what starts it, when it runs, the checks in their
/// order, where a check that fails leads, and the end.
public struct FlowChart: Equatable, Sendable {
    /// One colour for each meaning, the same on each page (docs/auto-git/design.md, Flow charts).
    public enum Role: Sendable { case start, check, waits, skipped, needsYou, failed, done, merged }

    public struct Part: Equatable, Sendable {
        public var symbol: String
        public var role: Role
        public var title: String
        /// Under the title: the value of the setting, or what the part means.
        public var detail: String
        /// The full sentence, for the popover and VoiceOver.
        public var phrase: String
        public var isOff: Bool
        /// The setting that the popover leads to; nil when the part has none.
        public var setting: String?

        public init(_ symbol: String, _ role: Role, _ title: String, _ detail: String = "", phrase: String, isOff: Bool = false, setting: String? = nil) {
            (self.symbol, self.role, self.title, self.detail) = (symbol, role, title, detail)
            (self.phrase, self.isOff, self.setting) = (phrase, isOff, setting)
        }
    }

    /// Where a check that fails leads, and the reason that the app then shows.
    public struct Exit: Equatable, Sendable {
        public var outcome: Part
        public var reason: String
        public init(_ outcome: Part, _ reason: String) { (self.outcome, self.reason) = (outcome, reason) }
    }

    public struct Check: Equatable, Sendable {
        public var part: Part
        public var exits: [Exit]
        /// The start that this check is for (its index in `starts`); nil: for each start.
        public var only: Int?
        public init(_ part: Part, exits: [Exit], only: Int? = nil) { (self.part, self.exits, self.only) = (part, exits, only) }
    }

    public var starts: [Part]
    public var clock: Part
    /// One line on how the checks give their reasons.
    public var note: String
    public var checks: [Check]
    public var end: Part
    /// What can follow the end; often off.
    public var next: Part?
    /// The end that the settings do not pick, in the place of `next`, on a branch of its own from the last check.
    public var other: Part?

    public init(starts: [Part], clock: Part, note: String, checks: [Check], end: Part, next: Part? = nil, other: Part? = nil) {
        (self.starts, self.clock, self.note, self.checks) = (starts, clock, note, checks)
        (self.end, self.next, self.other) = (end, next, other)
    }

    var isOff: Bool { clock.isOff }

    /// The name of a start without its value: "Requests" of "Requests: hubot".
    func name(ofStart i: Int) -> Substring { starts[i].title.prefix { $0 != ":" } }

    func isOn(start i: Int) -> Bool { !isOff && !starts[i].isOff }

    /// An outcome tile with the checks that lead to it.
    struct Group: Equatable {
        var outcome: Part
        var checks: [Int]
        var reasons: [String]
    }

    /// The outcome tiles from left to right. An outcome comes again where one tile for all its checks would need lines
    /// that cross: a check adds to the last tile when the outcome is the same, else it opens a new one. Of the outcomes
    /// of one check, the one that the last tile has comes first, and the one that the next check has too comes last.
    var groups: [Group] {
        let on = checks.indices.filter { !checks[$0].part.isOff && !checks[$0].exits.isEmpty }
        var out: [Group] = []
        for (n, i) in on.enumerated() {
            var exits = checks[i].exits
            let first = exits.firstIndex { $0.outcome == out.last?.outcome }.map { exits.remove(at: $0) }
            let next = n + 1 < on.count ? checks[on[n + 1]].exits.map(\.outcome) : []
            let last = exits.firstIndex { next.contains($0.outcome) }.map { exits.remove(at: $0) }
            for e in [first].compactMap(\.self) + exits + [last].compactMap(\.self) {
                if out.last?.outcome == e.outcome {
                    out[out.count - 1].checks.append(i)
                    out[out.count - 1].reasons.append(e.reason)
                } else {
                    out.append(Group(outcome: e.outcome, checks: [i], reasons: [e.reason]))
                }
            }
        }
        return out
    }
}

extension FlowChart.Role {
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

    /// The fill of a tile and its lines: the system colour, darker where the white glyph would be under 3:1.
    var fill: Color {
        let step: CGFloat = switch self {
        case .done: 0.18
        case .needsYou: 0.15
        case .skipped, .waits: 0.12
        default: 0
        }
        return Color(nsColor: NSColor(name: nil) { [base] appearance in
            var c = base
            appearance.performAsCurrentDrawingAppearance { c = base.usingColorSpace(.sRGB) ?? base }
            return c.blended(withFraction: step, of: .black) ?? c
        })
    }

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
struct FlowTile: View {
    let part: FlowChart.Part
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 40 ? Radius.card : size >= 26 ? Radius.box : Radius.row)
        Image(systemName: part.symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(part.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(part.role.glyph))
            .frame(width: size, height: size)
            .background(part.isOff ? AnyShapeStyle(.clear) : AnyShapeStyle(part.role.fill), in: shape)
            .overlay { if part.isOff { shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) } }
    }
}

/// A line through points with an arrowhead at its last point.
struct FlowArrow: View {
    let points: [CGPoint]
    let color: AnyShapeStyle
    var dashed = false
    var hasHead = true
    static let headLength: CGFloat = 10, headWidth: CGFloat = 12

    init(_ points: [CGPoint], _ color: some ShapeStyle, dashed: Bool = false, hasHead: Bool = true) {
        (self.points, self.color, self.dashed, self.hasHead) = (points, AnyShapeStyle(color), dashed, hasHead)
    }

    var body: some View {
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

/// The places of the wide chart for one width.
struct FlowLayout {
    struct Track: Equatable {
        var stubs: [CGFloat], target: CGFloat, level = 0, width: CGFloat = 0
        var span: ClosedRange<CGFloat> { min(stubs.min()!, target)...max(stubs.max()!, target) }
    }

    static let endWidth: CGFloat = 104, checkTile: CGFloat = 38
    let width: CGFloat, column: CGFloat, tracks: [Track]

    /// The room beside the end: `endWidth`, and 8 pt for the branch to `other`.
    private static func side(_ chart: FlowChart) -> CGFloat { chart.other == nil ? endWidth : endWidth + 8 }

    static func fits(_ chart: FlowChart, in width: CGFloat) -> Bool {
        CGFloat(chart.checks.count) * (chart.other == nil ? 56 : 50) + side(chart) <= width
    }

    func x(_ check: Int) -> CGFloat { column * (CGFloat(check) + 0.5) }
    var endX: CGFloat { width - Self.endWidth / 2 }
    var branchX: CGFloat { width - Self.endWidth - 4 }
    /// Smaller in a narrow column, so that an arrow with its head shows between two tiles.
    var tile: CGFloat { min(Self.checkTile, column - 18) }
    var levels: Int { (tracks.map(\.level).max() ?? 0) + 1 }

    init(_ chart: FlowChart, width: CGFloat) {
        let side = Self.side(chart)
        let column = (width - side) / CGFloat(max(chart.checks.count, 1))
        let groups = chart.groups
        var tracks = groups.indices.map { g in
            let stubs = groups[g].checks.map { i in
                let own = groups.indices.filter { groups[$0].checks.contains(i) }
                return column * (CGFloat(i) + 0.5) + (CGFloat(own.firstIndex(of: g)!) - CGFloat(own.count - 1) / 2) * 11
            }
            return Track(stubs: stubs, target: (stubs.first! + stubs.last!) / 2)
        }
        // Each tile as near to the middle of its checks as the text of its neighbours permits.
        let right = width - side + 8, edge: CGFloat = 39
        let gap = min(94, (right - 2 * edge) / CGFloat(max(tracks.count - 1, 1)))
        for i in tracks.indices { tracks[i].target = max(tracks[i].target, i == 0 ? edge : tracks[i - 1].target + gap) }
        for i in tracks.indices.reversed() { tracks[i].target = min(tracks[i].target, i == tracks.count - 1 ? right - edge : tracks[i + 1].target - gap) }
        for i in tracks.indices {
            // A small step beside a line of its own looks like an error: go straight.
            if let near = tracks[i].stubs.first(where: { abs($0 - tracks[i].target) < 12 }) { tracks[i].target = near }
        }
        for i in tracks.indices {
            let before = i == 0 ? tracks[i].target : (tracks[i].target - tracks[i - 1].target) / 2
            let after = i == tracks.count - 1 ? right - tracks[i].target : (tracks[i + 1].target - tracks[i].target) / 2
            tracks[i].width = min(2 * min(before, after) - 6, 300)
        }
        // A line is above another when it starts inside the other, so that the two do not cross.
        for _ in tracks.indices {
            for o in tracks.indices {
                for p in tracks.indices where p != o && tracks[p].stubs.contains(where: { $0 > tracks[o].span.lowerBound && $0 < tracks[o].span.upperBound }) {
                    tracks[o].level = max(tracks[o].level, tracks[p].level + 1)
                }
            }
        }
        (self.width, self.column, self.tracks) = (width, column, tracks)
    }
}

/// Puts each text at its place across, and is as tall as the tallest.
private struct AcrossLayout: Layout {
    let places: [(x: CGFloat, width: CGFloat)]
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: zip(subviews, places).map { $0.sizeThatFits(ProposedViewSize(width: $1.width, height: nil)).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places) {
            view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY), anchor: .top, proposal: ProposedViewSize(width: place.width, height: nil))
        }
    }
}

/// The view state of one chart; its page owns it (docs/auto-git/adr/0001-command-line-tools-only.md).
@MainActor @Observable public final class FlowChartState {
    var width: CGFloat = 0
    var open: String?
    /// The setting of Show Setting, while the popover closes.
    var leaving: String?
    public init() {}
}

/// The chart of a rule at the top of its settings page: a line through the checks, or one column in a narrow window.
/// A click on a part shows its sentence, and leads to its setting.
public struct FlowChartView: View {
    private let chart: FlowChart
    private let showSetting: (String) -> Void
    private let state: FlowChartState

    public init(_ chart: FlowChart, state: FlowChartState, showSetting: @escaping (String) -> Void) {
        (self.chart, self.showSetting) = (chart, showSetting)
        self.state = state
    }

    public var body: some View {
        Group {
            if FlowLayout.fits(chart, in: state.width) { wide(FlowLayout(chart, width: state.width)) } else { narrow }
        }
        // With no minimum, the wide chart would hold its width, and the page could not get narrower with its window.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { state.width = $0 }
        .accessibilityElement(children: .contain)
        // The state outlives the page, so an open popover would come back with it.
        .onDisappear { state.open = nil }
    }

    /// The colour of a line or a name; grey in a chart that is off.
    private func live(_ style: some ShapeStyle) -> AnyShapeStyle { chart.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(style) }

    private static let small = Font.subheadline

    /// A tile that opens the popover of its part.
    private func button(_ id: String, _ part: FlowChart.Part, size: CGFloat, says label: String) -> some View {
        Button { state.open = id } label: { FlowTile(part: part, size: size).contentShape(.rect) }
            .buttonStyle(.plain)
            .popover(isPresented: Binding(get: { state.open == id }, set: { if !$0, state.open == id { state.open = nil } })) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(part.phrase).fixedSize(horizontal: false, vertical: true)
                    if let setting = part.setting {
                        Button("Show Setting") { (state.open, state.leaving) = (nil, setting) }
                    }
                }
                .padding(Space.sm).frame(width: 260, alignment: .leading)
                // An open popover has the keyboard focus, so the page can give it to the setting only after the popover closed.
                .onDisappear {
                    guard let setting = state.leaving else { return }
                    state.leaving = nil
                    showSetting(setting)
                }
            }
            .help(part.phrase)
            .accessibilityLabel(label)
    }

    private func says(_ check: Int) -> String {
        let c = chart.checks[check]
        return (["Check \(check + 1) of \(chart.checks.count): \(c.part.phrase)"]
            + (c.part.isOff ? off(c.part) : c.exits.map { "If not, \($0.outcome.title): \($0.reason)." })
            + (c.only.map { ["Only for \(chart.name(ofStart: $0))."] } ?? [])).joined(separator: " ")
    }

    /// The clock tells that the whole chart is off, so its parts do not.
    private func off(_ part: FlowChart.Part) -> [String] { part.isOff && !chart.isOff ? ["Off."] : [] }

    /// The start on the corner of a check. A dashed line is too fine for it, so it is grey when it is off.
    private func badge(_ start: Int) -> FlowChart.Part {
        var part = chart.starts[start]
        if !chart.isOn(start: start) { (part.isOff, part.role) = (false, .skipped) }
        return part
    }

    private func says(start: FlowChart.Part) -> String { (["Start: \(start.phrase)"] + off(start)).joined(separator: " ") }

    /// A line of the starts. One start that is off has a grey line of its own; the others stay blue.
    private func startLine(_ points: [CGPoint], on: Bool, hasHead: Bool = false) -> FlowArrow {
        FlowArrow(points, on ? AnyShapeStyle(FlowChart.Role.start.fill) : AnyShapeStyle(.secondary), dashed: !on, hasHead: hasHead)
    }

    private func onlyText(_ start: Int) -> some View {
        Text("\(chart.name(ofStart: start)) only").font(Self.small)
            .foregroundStyle(chart.isOn(start: start) ? chart.starts[start].role.text : AnyShapeStyle(.secondary))
    }

    private func check(_ i: Int, size: CGFloat) -> some View {
        button("check\(i)", chart.checks[i].part, size: size, says: says(i))
            .overlay(alignment: .topTrailing) {
                if let only = chart.checks[i].only { FlowTile(part: badge(only), size: 15).offset(x: 5, y: -5).allowsHitTesting(false).accessibilityHidden(true) }
            }
    }

    private static let startTile: CGFloat = 44, clockTile: CGFloat = 34, outcomeTile: CGFloat = 34, endTile: CGFloat = 50
    private static let startY: CGFloat = 24, joinY: CGFloat = 60, clockY: CGFloat = 107, checkY: CGFloat = 188
    private static let labelY = checkY + FlowLayout.checkTile / 2 + 5, stubY = labelY + 33, laneY = stubY + 12, laneStep: CGFloat = 13

    private func wide(_ l: FlowLayout) -> some View {
        let outcomeTop = Self.laneY + CGFloat(max(l.levels - 1, 1)) * Self.laneStep + 24
        let below = chart.next ?? chart.other
        return VStack(alignment: .leading, spacing: Space.xxs) {
            ZStack(alignment: .topLeading) {
                arrows(l, outcomeTop: outcomeTop).accessibilityHidden(true)
                startRow(l)
                checkRow(l)
                ForEach(l.tracks.indices, id: \.self) { g in
                    let group = chart.groups[g]
                    button("outcome\(g)", group.outcome, size: Self.outcomeTile, says: "\(group.outcome.title): \(group.reasons.joined(separator: ", ")). \(group.outcome.phrase)")
                        .position(x: l.tracks[g].target, y: outcomeTop + Self.outcomeTile / 2)
                }
                button("end", chart.end, size: Self.endTile, says: "End: \(chart.end.phrase)").position(x: l.endX, y: Self.checkY)
                if let below { belowButton(below, size: Self.outcomeTile).position(x: l.endX, y: outcomeTop + Self.outcomeTile / 2) }
            }
            .frame(width: l.width, height: l.tracks.isEmpty && below == nil ? Self.labelY + 67 : outcomeTop + Self.outcomeTile, alignment: .topLeading)
            AcrossLayout(places: l.tracks.map { ($0.target, $0.width) } + [(l.endX, FlowLayout.endWidth - 4)], width: l.width) {
                ForEach(l.tracks.indices, id: \.self) { g in
                    VStack(spacing: 0) {
                        Text(chart.groups[g].outcome.title).fontWeight(.semibold).fixedSize().foregroundStyle(chart.groups[g].outcome.role.text)
                        Text(PartText.sentence(chart.groups[g].reasons)).font(Self.small)
                    }
                }
                VStack(spacing: 0) {
                    if let below {
                        Text(below.title).foregroundStyle(below.isOff ? AnyShapeStyle(.secondary) : below.role.text)
                        Text(below.isOff && below.detail.isEmpty ? "Off" : below.detail).font(Self.small).foregroundStyle(.secondary)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .accessibilityHidden(true)
        }
    }

    /// The part under the end: `next` or `other`.
    private func belowButton(_ part: FlowChart.Part, size: CGFloat) -> some View {
        button("below", part, size: size, says: ([part.phrase] + (chart.other == nil ? off(part) : ["Not picked."])).joined(separator: " "))
    }

    @ViewBuilder private func arrows(_ l: FlowLayout, outcomeTop: CGFloat) -> some View {
        let first = l.x(0), step = startStep(l), off = chart.isOff
        ForEach(chart.starts.indices, id: \.self) { i in
            let x = first + step * CGFloat(i), on = chart.starts.indices[i...].contains(where: chart.isOn)
            if i > 0 {
                startLine([CGPoint(x: x, y: Self.joinY), CGPoint(x: x - step + (i == 1 ? 2 : 0), y: Self.joinY)], on: on)
                startLine([CGPoint(x: x - step / 2 + 10, y: Self.joinY), CGPoint(x: x - step / 2 - 5, y: Self.joinY)], on: on, hasHead: true)
            }
            startLine([CGPoint(x: x, y: Self.startY + Self.startTile / 2), CGPoint(x: x, y: Self.joinY)], on: chart.isOn(start: i))
        }
        startLine([CGPoint(x: first, y: Self.joinY), CGPoint(x: first, y: Self.clockY - Self.clockTile / 2 - 2)], on: !off, hasHead: true)
        startLine([CGPoint(x: first, y: Self.clockY + Self.clockTile / 2), CGPoint(x: first, y: Self.checkY - l.tile / 2 - 2)], on: !off, hasHead: true)
        ForEach(chart.checks.indices.dropFirst(), id: \.self) { i in
            FlowArrow([CGPoint(x: l.x(i - 1) + l.tile / 2, y: Self.checkY), CGPoint(x: l.x(i) - l.tile / 2 - 2, y: Self.checkY)], live(FlowChart.Role.check.fill), dashed: off)
        }
        if chart.other != nil {
            let y = outcomeTop + Self.outcomeTile / 2
            FlowArrow([CGPoint(x: l.branchX, y: Self.checkY), CGPoint(x: l.branchX, y: y), CGPoint(x: l.endX - Self.outcomeTile / 2 - 2, y: y)], .secondary, dashed: true)
        }
        FlowArrow([CGPoint(x: l.x(chart.checks.count - 1) + l.tile / 2, y: Self.checkY), CGPoint(x: l.endX - Self.endTile / 2 - 2, y: Self.checkY)], live(chart.end.role.fill), dashed: off)
        ForEach(l.tracks.indices, id: \.self) { g in
            let t = l.tracks[g], y = Self.laneY + CGFloat(t.level) * Self.laneStep, color = chart.groups[g].outcome.role.fill
            ForEach(t.stubs, id: \.self) { FlowArrow([CGPoint(x: $0, y: Self.stubY), CGPoint(x: $0, y: y)], color, hasHead: false) }
            if t.span.upperBound > t.span.lowerBound { FlowArrow([CGPoint(x: t.span.lowerBound, y: y), CGPoint(x: t.span.upperBound, y: y)], color, hasHead: false) }
            FlowArrow([CGPoint(x: t.target, y: y), CGPoint(x: t.target, y: outcomeTop - 2)], color)
        }
        if let next = chart.next {
            FlowArrow([CGPoint(x: l.endX, y: Self.labelY + 58), CGPoint(x: l.endX, y: outcomeTop - 2)], next.isOff ? AnyShapeStyle(.secondary) : AnyShapeStyle(next.role.fill), dashed: next.isOff)
        }
    }

    private func startStep(_ l: FlowLayout) -> CGFloat { (l.width - l.x(0)) / CGFloat(max(chart.starts.count, 2)) }

    @ViewBuilder private func startRow(_ l: FlowLayout) -> some View {
        let step = startStep(l)
        ForEach(chart.starts.indices, id: \.self) { i in
            let s = chart.starts[i], x = l.x(0) + step * CGFloat(i), w = step - 58
            button("start\(i)", s, size: Self.startTile, says: says(start: s)).position(x: x, y: Self.startY)
            PartText(part: s).frame(width: w, alignment: .leading).position(x: x + 30 + w / 2, y: Self.startY)
        }
        button("clock", chart.clock, size: Self.clockTile, says: chart.clock.phrase).position(x: l.x(0), y: Self.clockY)
        HStack(alignment: .lastTextBaseline) {
            PartText(part: chart.clock)
            Spacer()
            Text(chart.note).font(Self.small).foregroundStyle(.secondary)
        }
        .frame(width: l.width - l.x(0) - 26).position(x: (l.width + l.x(0) + 26) / 2, y: Self.clockY)
    }

    @ViewBuilder private func checkRow(_ l: FlowLayout) -> some View {
        ForEach(chart.checks.indices, id: \.self) { i in
            let part = chart.checks[i].part
            check(i, size: l.tile).position(x: l.x(i), y: Self.checkY)
            VStack(spacing: 0) {
                Text(part.title).fontWeight(.medium)
                Text(part.detail)
            }
            .font(Self.small).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(part.isOff ? .secondary : .primary)
            .frame(width: l.column - 2, height: 30, alignment: .top).position(x: l.x(i), y: Self.labelY + 15).accessibilityHidden(true)
        }
        if let only = chart.checks.compactMap(\.only).first, let i = chart.checks.firstIndex(where: { $0.only != nil }) {
            onlyText(only).fontWeight(.medium).fixedSize()
                .frame(width: 0, alignment: .leading).position(x: l.x(i) + (i == 0 ? 28 : -14), y: Self.checkY - FlowLayout.checkTile / 2 - 14).accessibilityHidden(true)
        }
        VStack(spacing: 0) {
            Text(chart.end.title).fontWeight(.semibold).minimumScaleFactor(0.8).foregroundStyle(live(chart.end.role.text))
            Text(chart.end.detail).font(Self.small).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).lineLimit(2)
        .frame(width: FlowLayout.endWidth - 4, height: 62, alignment: .top).position(x: l.endX, y: Self.checkY + Self.endTile / 2 + 4 + 31).accessibilityHidden(true)
    }

    private var narrow: some View {
        VStack(alignment: .leading, spacing: 0) {
            let rail = chart.starts.count > 1
            ForEach(chart.starts.indices, id: \.self) { i in
                let s = chart.starts[i], last = i == chart.starts.count - 1, under: CGFloat = last ? 20 : 8
                HStack(spacing: Space.xs) {
                    button("start\(i)", s, size: 34, says: says(start: s))
                    PartText(part: s)
                }
                .padding(.leading, rail ? 43 : 0).padding(.bottom, under)
                .background(alignment: .leading) {
                    GeometryReader { g in
                        let y = (g.size.height - under) / 2
                        if rail {
                            if i > 0 { startLine([CGPoint(x: 17, y: 0), CGPoint(x: 17, y: y)], on: chart.starts.indices[..<i].contains(where: chart.isOn)) }
                            startLine([CGPoint(x: 17, y: y), CGPoint(x: 43, y: y)], on: chart.isOn(start: i))
                        }
                        startLine([CGPoint(x: 17, y: rail ? y : y + 17), CGPoint(x: 17, y: g.size.height - (last ? 2 : 0))],
                                  on: chart.starts.indices[...i].contains(where: chart.isOn), hasHead: last)
                    }
                }
            }
            row("clock", chart.clock, size: 34, says: chart.clock.phrase, arrow: (FlowChart.Role.start.fill, false)) { PartText(part: chart.clock) }
            ForEach(chart.checks.indices, id: \.self) { i in
                let c = chart.checks[i]
                HStack(alignment: .top, spacing: Space.xs) {
                    check(i, size: 26).frame(width: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(Text(c.part.title).fontWeight(.medium))  \(Text(c.part.detail))").foregroundStyle(c.part.isOff ? .secondary : .primary)
                            if let only = c.only { onlyText(only) }
                        }
                        .frame(minHeight: 26)
                        .accessibilityHidden(true)
                        if !c.part.isOff {
                            ForEach(c.exits.indices, id: \.self) { e in
                                let exit = c.exits[e]
                                HStack(spacing: 6) {
                                    FlowArrow([CGPoint(x: -23, y: 9), CGPoint(x: 20, y: 9)], exit.outcome.role.fill).frame(width: 20, height: 18)
                                    FlowTile(part: exit.outcome, size: 20)
                                    Text("\(Text(exit.outcome.title).fontWeight(.medium)) \(exit.reason)").font(Self.small).fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityHidden(true)
                            }
                        }
                        if i == chart.checks.count - 1, let other = chart.other {
                            HStack(spacing: 6) {
                                FlowArrow([CGPoint(x: -23, y: 13), CGPoint(x: 20, y: 13)], .secondary, dashed: true).frame(width: 20, height: 26)
                                belowButton(other, size: 26)
                                PartText(part: other)
                            }
                        }
                    }
                }
                .padding(.bottom, 18)
                .background(alignment: .leading) {
                    let color = live(i == chart.checks.count - 1 ? chart.end.role.fill : FlowChart.Role.check.fill)
                    GeometryReader { g in FlowArrow([CGPoint(x: 17, y: 26), CGPoint(x: 17, y: g.size.height - 2)], color, dashed: chart.isOff) }
                }
            }
            row("end", chart.end, size: 34, says: "End: \(chart.end.phrase)", arrow: chart.next.map { ($0.isOff ? .secondary : $0.role.fill, $0.isOff) }) { PartText(part: chart.end) }
            if let next = chart.next {
                HStack(spacing: Space.xs) { belowButton(next, size: 34); PartText(part: next) }.padding(.bottom, 6)
            }
            Text(chart.note).font(Self.small).foregroundStyle(.secondary).padding(.top, 4)
        }
    }

    private func down(_ color: some ShapeStyle, _ height: CGFloat, dashed: Bool = false) -> some View {
        FlowArrow([CGPoint(x: 17, y: 0), CGPoint(x: 17, y: height - 2)], live(color), dashed: dashed || chart.isOff).frame(width: 34, height: height)
    }

    /// `arrow`: the line to the next row.
    private func row(_ id: String, _ part: FlowChart.Part, size: CGFloat, says label: String, arrow: (color: Color, dashed: Bool)?, @ViewBuilder text: () -> some View) -> some View {
        HStack(spacing: Space.xs) {
            button(id, part, size: size, says: label)
            text()
        }
        .padding(.bottom, arrow.map { $0.dashed ? 30 : 20 } ?? 6)
        .overlay(alignment: .bottomLeading) {
            if let arrow { down(arrow.color, arrow.dashed ? 30 : 20, dashed: arrow.dashed) }
        }
    }
}

/// The title of a part with its detail under it.
private struct PartText: View {
    let part: FlowChart.Part

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(part.title).fontWeight(.semibold)
            Text(part.isOff && part.detail.isEmpty ? "Off" : part.detail).font(.subheadline)
        }
        .foregroundStyle(part.isOff ? .secondary : .primary)
        .accessibilityHidden(true)
    }

    /// "draft", "CI running" as "Draft, CI running".
    static func sentence(_ reasons: [String]) -> String {
        let text = reasons.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
