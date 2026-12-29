import AutoGitCore
import RoundsUI
import SwiftUI

extension Color {
    /// Secondary text of the roomy look at 4.5:1 or more. The secondary colour of the system is 3.9:1 on white.
    static let quiet = Color.readable(.secondaryLabelColor, light: 0.18, dark: 0.1)
}

/// A row of Activity (LST-2, D74): the mark, the title, what happened with the PR beside it, and plain lines for the risk
/// paths and the errors. The time and a button are at the end, or under the text when the list is narrow.
struct RoomyRowView: View {
    static let markWidth: CGFloat = 22
    /// From the mark to the title.
    static let textEdge = markWidth + Space.sm
    private static let dot = "  ·  "

    let row: PRRow
    /// A row in a fold line.
    var small = false
    var narrow = false
    var commands: [RowCommand] = []
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }
    private var quiet: Color { selected ? .white.opacity(0.85) : .quiet }

    var body: some View {
        HStack(alignment: .top, spacing: Space.sm) {
            mark.padding(.top, -3)
            HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font((small ? Font.callout : .body).weight(.medium)).lineLimit(2)
                    facts
                    // The error and when it came again are two thoughts, so they get more room than two risk paths.
                    if !row.notes.isEmpty {
                        VStack(alignment: .leading, spacing: row.mark.tone == .failed ? 6 : 3) {
                            ForEach(Array(row.notes.enumerated()), id: \.offset) { Text($1).font(.callout).lineLimit(8) }
                        }
                    }
                    if narrow, hasEnd { HStack(spacing: Space.sm) { end }.padding(.top, 2) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !narrow, hasEnd { VStack(alignment: .trailing, spacing: 6) { end } }
            }
        }
    }

    private var hasEnd: Bool { row.time != nil || !commands.isEmpty }

    @ViewBuilder private var end: some View {
        if let time = row.time { Text(time.text).font(.callout.monospacedDigit()).foregroundStyle(quiet).fixedSize() }
        ForEach(commands) { Button($0.title, action: $0.action).fixedSize() }
    }

    /// A state that holds now has a filled tile; a thing that happened has a plain symbol. A skip has none: its words say it.
    @ViewBuilder private var mark: some View {
        let shape = Image(systemName: row.mark.symbol).frame(width: Self.markWidth, height: Self.markWidth)
        if row.mark.filled {
            shape.font(.caption.weight(.semibold))
                .foregroundStyle(row.mark.tone == .waits ? Color(nsColor: .black) : .white)
                .background(row.mark.tone.color, in: .rect(cornerRadius: Radius.row))
        } else {
            shape.font(.body.weight(.medium))
                .foregroundStyle(selected ? .white : color(row.mark.tone))
                .opacity(row.mark == .skipped ? 0 : 1)
        }
    }

    private func color(_ tone: RowMark.Tone) -> Color { selected ? .white : tone == .muted ? .quiet : tone.textColor }

    /// What happened and the PR on one line, else on a line each, so no separator starts a line.
    @ViewBuilder private var facts: some View {
        let state = [row.status.map { ($0, true) }].compactMap { $0 } + row.reasons.map { ($0, false) }
        let pr = row.subtitle.isEmpty ? [] : [(Chip(row.subtitle.replacing(" · ", with: Self.dot), tone: .muted), false)]
        if !state.isEmpty || !pr.isEmpty {
            ViewThatFits(in: .horizontal) {
                line(state + pr).lineLimit(1)
                VStack(alignment: .leading, spacing: 3) {
                    if !state.isEmpty { line(state).lineLimit(8) }
                    if !pr.isEmpty { line(pr).lineLimit(2) }
                }
            }
            .font(.callout)
        }
    }

    private func line(_ parts: [(chip: Chip, isStatus: Bool)]) -> Text {
        parts.enumerated().reduce(Text("")) { text, part in
            let (chip, isStatus) = part.element
            let words = Text(chip.text).fontWeight(isStatus ? .medium : .regular).foregroundStyle(chip.tone == .muted ? quiet : color(chip.tone))
            return part.offset == 0 ? words : Text("\(text)\(Text(Self.dot).foregroundStyle(quiet))\(words)")
        }
    }

    /// The row after its title, as VoiceOver reads it.
    static func spoken(_ row: PRRow) -> String {
        ([row.status?.text] + row.reasons.map(\.text) + [row.subtitle] + row.notes + [row.time?.text])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
