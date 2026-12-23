import AppKit
import AutoGitCore
import RoundsUI
import SwiftUI

/// The details of an open My PRs row (PRS-9, D34), below the row: a label column in the secondary colour, then the
/// failed and running checks (a click opens a check's page) and the count of passed ones, the reviews, the unresolved
/// threads and the Linear keys. Opening the row fetches the details (`PRsModel.loadDetails`).
struct PRDetailsView: View {
    let row: PRRow
    let model: PRsModel
    let state: PRListState

    var body: some View {
        let pr = model.ownPR(row)
        content(pr.flatMap { model.details.entry($0.url, head: $0.headOid) })
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: Radius.box))
            .overlay { RoundedRectangle(cornerRadius: Radius.box).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Details of \(row.title)")
            // Each opening asks again; the model skips the fetch while the details of this commit are fresh.
            .task(id: pr.map { $0.url.absoluteString + " " + $0.headOid }) {
                if let pr { model.loadDetails(pr) }
            }
    }

    @ViewBuilder private func content(_ entry: PRDetailsCache.Entry?) -> some View {
        switch entry {
        case .loaded(let d, _)?:
            VStack(alignment: .leading, spacing: 3) {
                line("Checks") { checks(d) }
                line("Reviews") { reviews(d) }
                line("Threads") {
                    if d.unresolvedThreads == 0 { Text("None").foregroundStyle(.secondary) } else { Text("\(d.unresolvedThreads) unresolved") }
                }
                if !row.issues.isEmpty {
                    line("Linear") {
                        Flow {
                            ForEach(row.issues, id: \.key) { issue in
                                DetailLink(url: issue.url, help: "Open \(issue.key) in Linear", name: "Linear issue \(issue.key)",
                                           hoverID: row.id + " details " + issue.key, state: state) { Text(issue.key) }
                            }
                        }
                    }
                }
            }
        case .failed(let text)?:
            // GEN-3: the gh message, selectable.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Error")
                Text(text).textSelection(.enabled)
            }
        case .loading?, nil:
            ProgressView().controlSize(.small).accessibilityLabel("Loading details")
        }
    }

    private func line<V: View>(_ label: String, @ViewBuilder _ value: () -> V) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func checks(_ d: PRDetails) -> some View {
        if d.failed.isEmpty && d.running.isEmpty && d.passed == 0 {
            Text("No checks").foregroundStyle(.secondary)
        } else {
            let marked = d.failed.map { ($0, RowMark.ciFailing, "failed") } + d.running.map { ($0, RowMark.ciRunning, "running") }
            Flow {
                ForEach(Array(marked.enumerated()), id: \.offset) { i, item in
                    let (check, mark, word) = item
                    let label = HStack(spacing: 4) {
                        Image(systemName: mark.symbol).foregroundStyle(mark.tone.color)
                        Text(check.name).lineLimit(1)
                    }
                    if let url = check.url {
                        DetailLink(url: url, help: "Open the page of \(check.name)", name: "\(check.name), \(word)",
                                   hoverID: "\(row.id) details check \(i)", state: state) { label }
                    } else {
                        label.accessibilityElement(children: .ignore).accessibilityLabel("\(check.name), \(word)")
                    }
                }
                if d.passed > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: RowMark.ciPassing.symbol).foregroundStyle(RowMark.ciPassing.tone.color)
                        Text("\(d.passed) passed")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(d.passed) passed")
                }
                if d.unseenChecks > 0 {
                    Text("\(d.unseenChecks) more on GitHub").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func reviews(_ d: PRDetails) -> some View {
        if d.reviews.isEmpty {
            Text("None").foregroundStyle(.secondary)
        } else {
            Flow {
                ForEach(Array(d.reviews.enumerated()), id: \.offset) { _, r in
                    HStack(spacing: 4) {
                        Image(systemName: Self.symbol(r)).foregroundStyle(r.tone.color)
                        Text("\(r.login) \(r.text)").lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(r.login), \(r.text)")
                }
            }
        }
    }

    /// The shape differs for each state, so colour is never the only cue.
    private static func symbol(_ r: PRDetails.Review) -> String {
        switch r.state {
        case "APPROVED": "checkmark"
        case "CHANGES_REQUESTED": RowMark.status(Chip.reason("changes requested"), ci: .none).symbol
        case "PENDING": "circle"
        case "COMMENTED": "text.bubble"
        default: "minus.circle"
        }
    }
}

/// A link in the details: the grey hover fill outside the layout, the tooltip and the VoiceOver name.
private struct DetailLink<Label: View>: View {
    let url: URL
    let help: String
    let name: String
    let hoverID: String
    let state: PRListState
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: { label().contentShape(.rect) }
            .buttonStyle(.plain)
            .background {
                RoundedRectangle(cornerRadius: Radius.chip).fill(Color.primary.opacity(state.hoveredMark == hoverID ? Fill.hover : 0)).padding(-2)
            }
            .onHover { inside in
                if inside { state.hoveredMark = hoverID } else if state.hoveredMark == hoverID { state.hoveredMark = nil }
            }
            .help(help)
            .accessibilityLabel(name)
    }
}

/// Items in lines that wrap at the proposed width, 12 pt apart by default; an item wider than a line gets the line's width.
struct Flow: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            s.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                    proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let ideal = s.sizeThatFits(.unspecified)
            let w = min(ideal.width, width)
            let size = w < ideal.width ? s.sizeThatFits(ProposedViewSize(width: w, height: nil)) : ideal
            if x > 0 && x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            maxX = max(maxX, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (frames, CGSize(width: maxX, height: y + lineHeight))
    }
}
