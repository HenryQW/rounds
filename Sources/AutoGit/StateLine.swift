import AppKit
import AutoGitCore
import RoundsUI
import SwiftUI

/// The state of Automation and its one Start or Stop button (D53): the dot, the state word and the detail of
/// `StatusLine`. Every place that shows the state uses this view, so the words and the colours are the same: the foot
/// of the session window (ATT-3) and the toolbar of the Rounds window (WIN-2).
struct AutoGitStateLine: View {
    enum Layout {
        /// One line with the name, for the foot of the session window: "Automation · Stopped" and the short detail.
        case line
        /// The name, the state and the button, for the toolbar of the Rounds window. A narrow window has no room for the name.
        case toolbar(isNarrow: Bool)
    }

    let model: AutoGitModel
    let layout: Layout
    /// Runs after a command of the line opened the Rounds window.
    var opened: () -> Void = {}
    /// A click on the text, where it is a button.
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
        case .toolbar(let isNarrow):
            HStack(spacing: Space.sm) {
                label(status, state: status.word) { Self.toolbarText(status, isNarrow: isNarrow) }
                .help("Open Automation")
                button.buttonStyle(.bordered).controlSize(.small)
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
        }
    }

    static func toolbarText(_ status: StatusLine, isNarrow: Bool) -> some View {
        HStack(spacing: Space.xs) {
            dot(status)
            if !isNarrow { Text("Automation").foregroundStyle(.secondary) }
            Text(status.word).fontWeight(.medium)
        }
        .lineLimit(1)
    }

    /// The text: a button where a click does something, and one element for VoiceOver.
    @ViewBuilder private func label(_ status: StatusLine, state: String? = nil, @ViewBuilder _ text: () -> some View) -> some View {
        let spoken = (["Automation", state ?? status.state] + (status.next.map { [$0] } ?? []) + [status.last]).joined(separator: ". ")
        if let textAction {
            Button(action: textAction) { text().contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(spoken)
        } else {
            text().accessibilityElement(children: .ignore).accessibilityLabel(spoken)
        }
    }

    static func buttonTitle(isOn: Bool) -> String { isOn ? "Stop" : "Start…" }

    @ViewBuilder private var button: some View {
        if model.isOn {
            Button(Self.buttonTitle(isOn: true)) { model.stop() }.help("Stop the passes").accessibilityLabel("Stop Automation")
        } else {
            // No gh or no gh login: a pass would fail, so it does not start (GH-3).
            Button(Self.buttonTitle(isOn: false)) { model.askToStart(opened: opened) }
                .disabled(model.prs.github?.blocksJob ?? false)
                .help("Asks first. Then a pass runs now, and on the timer.")
                .accessibilityLabel("Start Automation…")
        }
    }

    private func line(_ status: StatusLine, name: Bool, detail: String?) -> some View {
        HStack(spacing: Space.xs) {
            Self.dot(status)
            Text(name ? "Automation · \(status.state)" : status.state).font(.caption.weight(.medium))
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private static func dot(_ status: StatusLine) -> some View {
        Image(systemName: "circle.fill").font(.system(size: 8, weight: .semibold)).foregroundStyle(status.tone.color).frame(width: 8)
            .accessibilityHidden(true)
    }
}
