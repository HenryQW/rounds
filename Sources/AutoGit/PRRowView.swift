import AutoGitCore
import RoundsUI
import SwiftUI

extension Color {
    /// The grey text of My PRs and Activity at 4.5:1 or more. The secondary colour of the system is 3.9:1 on white.
    static let quiet = Color.readable(.secondaryLabelColor, light: 0.18, dark: 0.1)
}

/// The one row of My PRs and Activity (LST-2).
struct PRRowView: View {
    static let markWidth: CGFloat = 22
    /// From the mark to the title.
    static let textEdge = markWidth + Space.sm
    private static let iconSize: CGFloat = 20

    let row: PRRow
    let state: PRListState
    /// A row in a fold line.
    var small = false
    var isSelected = false
    /// The room for the icons is always there, also while an action runs, so nothing moves.
    var hasIconRoom = false
    /// The buttons, and the icons only while they show. The row does not read the hover and the selection from `state`:
    /// then each move of the pointer would draw each row again.
    var commands: [RowCommand] = []
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }
    /// The grey text on the accent fill: 4.5:1 or more.
    static let selectedQuiet = Color.white.opacity(0.9)
    private var quiet: Color { selected ? Self.selectedQuiet : .quiet }
    private var narrow: Bool { state.narrow }
    private var icons: [RowCommand] { commands.filter { $0.symbol != nil } }
    private var buttons: [RowCommand] { commands.filter { $0.isButton && $0.available } }

    var body: some View {
        HStack(alignment: .top, spacing: Space.sm) {
            mark
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(row.title).font((small ? Font.callout : .body).weight(.medium)).lineLimit(2).help(row.title)
                    .foregroundStyle(row.dimmed ? quiet : selected ? .white : .primary)
                // No separator between them, so none starts a line.
                OneLineOrTwo {
                    words.lineLimit(8)
                    greyLine.lineLimit(2)
                }
                ForEach(Array(row.notes.enumerated()), id: \.offset) { Text($1).font(.callout).lineLimit(8) }
                if narrow, row.time != nil || !buttons.isEmpty {
                    HStack(spacing: Space.sm) { end }
                        .frame(maxWidth: .infinity, minHeight: hasIconRoom ? Self.iconSize : 0, alignment: .leading)
                        .overlay(alignment: .trailing) { iconRow }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // The first line sits on the middle of the mark.
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !narrow {
                VStack(alignment: .trailing, spacing: Space.xs) { end }
                    .padding(.top, Space.xxs)
                    // My PRs has the most icons: four, with the gaps between them.
                    .frame(minWidth: hasIconRoom ? 4 * Self.iconSize + 3 * Space.xxs : 0, alignment: .trailing)
            }
        }
        .overlay(alignment: .bottomTrailing) { if !narrow { iconRow } }
    }

    @ViewBuilder private var end: some View {
        if let time = row.time { Text(time.text).font(.caption2.monospaced()).foregroundStyle(quiet).fixedSize() }
        ForEach(buttons) { Button($0.title, action: $0.action).fixedSize() }
    }

    @ViewBuilder private var iconRow: some View {
        if !icons.isEmpty, row.progress == nil {
            HStack(spacing: Space.xxs) {
                ForEach(icons) { c in
                    if let symbol = c.symbol, c.available {
                        RowCommandButton(command: c, symbol: symbol, hoverID: row.id + " " + c.title, state: state)
                    } else {
                        Color.clear.frame(width: Self.iconSize, height: Self.iconSize)
                    }
                }
            }
        }
    }

    /// A skip has no symbol: its words say it.
    private var mark: some View {
        let mark = row.mark, shape = Image(systemName: mark.glyph).frame(width: Self.markWidth, height: Self.markWidth)
        return Group {
            if mark.filled {
                shape.font(.caption.weight(.semibold))
                    .foregroundStyle(mark.tone.glyphColor)
                    .background(mark.tone.tile, in: .rect(cornerRadius: Radius.row))
            } else {
                shape.font(.body.weight(.medium)).foregroundStyle(color(mark.tone)).opacity(mark == .skipped ? 0 : 1)
            }
        }
    }

    private func color(_ tone: RowMark.Tone) -> Color { selected ? .white : tone.textColor }

    /// On the grey selection of a window that is not active, a role colour is under 4.5:1. The mark keeps it.
    private func wordColor(_ tone: RowMark.Tone) -> Color { isSelected && !selected ? .primary : color(tone) }

    @ViewBuilder private var words: some View {
        if !row.words.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Space.xxs) {
                if row.progress != nil { ProgressView().controlSize(.mini) }
                row.words.enumerated().reduce(Text("")) { text, part in
                    let word = Text(part.element.text).fontWeight(part.offset == 0 && !small ? .medium : .regular).foregroundStyle(wordColor(part.element.tone))
                    return part.offset == 0 ? word : Text("\(text)\(Text("\u{00A0}· ").foregroundStyle(quiet))\(word)")
                }
                .font(.callout)
            }
        }
    }

    @ViewBuilder private var greyLine: some View {
        if !row.greyLine.isEmpty || !row.issues.isEmpty {
            Group {
                if row.issues.isEmpty {
                    Self.monospacedNumber(row.greyLine)
                } else {
                    Flow(spacing: Space.xs, lineSpacing: Space.xxs) {
                        if !row.greyLine.isEmpty { Self.monospacedNumber(row.greyLine) }
                        ForEach(row.issues, id: \.key) { IssueMark(issue: $0, hoverID: row.id + " " + $0.key, state: state).font(.caption.monospaced()) }
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(quiet)
        }
    }

    /// The PR number is monospaced (DESIGN.md, Typography).
    private static func monospacedNumber(_ line: String) -> Text {
        guard let start = line.firstIndex(of: "#") else { return Text(line) }
        let end = line[start...].dropFirst().prefix(while: \.isNumber).endIndex
        return Text("\(Text(line[..<start]))\(Text(line[start..<end]).font(.caption.monospaced()))\(Text(line[end...]))")
    }

    /// The words of a ready PR, a draft and a row of a dry run say only the CI state, so the label names their mark.
    static func label(_ row: PRRow) -> String {
        let saysOnlyCI = row.status.map { status in [RowMark.ciPassing, .ciFailing, .ciRunning, .ciNone].contains { $0.name == status.text } } ?? true
        let named = saysOnlyCI && !row.words.contains { $0.text == row.mark.name }
        return named ? "\(row.mark.name), \(row.title)" : row.title
    }

    /// The row after its title.
    static func spoken(_ row: PRRow) -> String {
        (row.words.map(\.text) + [row.greyLine] + row.issues.map(\.key) + row.notes + [row.time?.text ?? ""])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Its views on one line, on one baseline, or on a line each when they do not fit. `ViewThatFits` with two stacks measures
/// each text more times, which made the first open of a long list slower.
private struct OneLineOrTwo: Layout {
    private typealias Item = (origin: CGPoint, size: CGSize, proposal: ProposedViewSize)

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).reduce(.zero) {
            CGSize(width: max($0.width, $1.origin.x + $1.size.width), height: max($0.height, $1.origin.y + $1.size.height))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, item) in zip(subviews, arrange(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + item.origin.x, y: bounds.minY + item.origin.y), proposal: item.proposal)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [Item] {
        let ideal = subviews.map { $0.dimensions(in: .unspecified) }
        if ideal.reduce(0, { $0 + $1.width }) + Space.sm * CGFloat(ideal.count - 1) <= width {
            let baseline = ideal.map { $0[.firstTextBaseline] }.max() ?? 0
            var x: CGFloat = 0
            return ideal.map { d in
                defer { x += d.width + Space.sm }
                return (CGPoint(x: x, y: baseline - d[.firstTextBaseline]), CGSize(width: d.width, height: d.height), .unspecified)
            }
        }
        var y: CGFloat = 0
        return subviews.map { view in
            let proposal = ProposedViewSize(width: width, height: nil), size = view.sizeThatFits(proposal)
            defer { y += size.height + Space.xxs }
            return (CGPoint(x: 0, y: y), size, proposal)
        }
    }
}
