import AppKit
import AutoGitCore
import RoundsUI
import SwiftUI

/// The state of House Rules and its one Start or Stop button (D53): the dot, the state word and the detail of
/// `StatusLine`. Every place that shows the state uses this view, so the words and the colours are the same: the foot
/// of the session window (ATT-3) and the head of the page Automation in the Rounds window (WIN-2).
struct AutoGitStateLine: View {
    enum Layout {
        /// One line with the name, for the foot of the session window: "House Rules · Stopped" and the short detail.
        case line
        /// The state with the next pass, under it the last pass, and the button, for the head of the page Automation.
        case page
        /// The dot and one or two words, for the row of the sidebar.
        case row
    }

    let model: AutoGitModel
    let layout: Layout
    /// Runs after a command of the line opened the Rounds window.
    var opened: () -> Void = {}
    /// A click on the text of the one line, where it is a button.
    var textAction: (() -> Void)?

    var body: some View {
        let status = model.statusLine
        switch layout {
        case .line:
            HStack(spacing: Space.xs) {
                // The most that fits, and no cut text: the detail gets shorter, then goes, then the name goes. The state
                // word is always whole.
                label(status) {
                    ViewThatFits(in: .horizontal) {
                        ForEach(status.briefs, id: \.self) { line(status, name: true, detail: $0) }
                        line(status, name: true, detail: nil)
                        line(status, name: false, detail: nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                button.fixedSize()
            }
        case .page:
            HStack(spacing: Space.md) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        // The dot centres on the middle of the capitals, as the dot of a session row does.
                        dot(status)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + NSFont.preferredFont(forTextStyle: .body).capHeight / 2 }
                        Text(status.pageState).fontWeight(.medium)
                    }
                    Text(status.pageLast).font(.callout).foregroundStyle(.secondary).padding(.leading, 8 + Space.xs)
                }
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                button.fixedSize()
            }
        case .row:
            HStack(spacing: Space.xs) {
                dot(status)
                Text(status.word).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .fixedSize()
        }
    }

    /// The text of the one line: a button where a click does something, and one element for VoiceOver.
    @ViewBuilder private func label(_ status: StatusLine, @ViewBuilder _ text: () -> some View) -> some View {
        let spoken = (["Automation", status.state] + (status.next.map { [$0] } ?? []) + [status.last]).joined(separator: ". ")
        if let textAction {
            Button(action: textAction) { text().contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(spoken)
        } else {
            text().accessibilityElement(children: .ignore).accessibilityLabel(spoken)
        }
    }

    @ViewBuilder private var button: some View {
        if model.isOn {
            Button("Stop") { model.stop() }.help("Stop the passes")
        } else {
            // No gh or no gh login: a pass would fail, so it does not start (GH-3).
            Button("Start…") { model.askToStart(opened: opened) }
                .disabled(model.prs.github?.blocksJob ?? false)
                .help("Asks first. Then a pass runs now, and on the timer.")
        }
    }

    private func line(_ status: StatusLine, name: Bool, detail: String?) -> some View {
        HStack(spacing: Space.xs) {
            dot(status)
            Text(name ? "Automation · \(status.state)" : status.state).font(.caption.weight(.medium))
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func dot(_ status: StatusLine) -> some View {
        Image(systemName: "circle.fill").font(.system(size: 8, weight: .semibold)).foregroundStyle(status.tone.color).frame(width: 8)
            .accessibilityHidden(true)
    }
}
