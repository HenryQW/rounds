import AppKit
import AutoGitCore
import RoundsUI
import SwiftUI

/// What the session window of Rounds shows of House Rules (D51): the user's pull requests that need the user, as rows of
/// Last Call, and one status row with the commands that the menu bar item had. House Rules has no surface of its own for
/// "something needs you": the pill and Last Call are the one place.
@MainActor public enum AutoGitAttention {
    /// Rounds sets it. It runs after `pullRequests` can have changed: a fetch, a setting, the switch.
    public static var changed: @MainActor () -> Void = {}
    private static var pending = false

    /// House Rules calls this at each change. Rounds hears one call, in the next turn of the main queue: a fetch changes
    /// several values, and the first change can come while the model is still being made.
    static func noteChange() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                pending = false
                changed()
            }
        }
    }

    /// The rows of the section Needs you of My PRs. Nil while House Rules is off or the PRs are not known (before the
    /// first load, with no network, with no gh): "not known" is not "none".
    public static var pullRequests: [PRRow]? {
        guard AutoGitFeature.isEnabled else { return nil }
        let prs = AutoGitModel.shared.prs
        return prs.openCount == nil ? nil : PRList.needsYou(prs.prs, config: prs.config)
    }

    /// The event notices with no more tries (EVT-7) that the user did not dismiss, newest first: rows of Last Call and
    /// failures in the pill. Empty while House Rules is off. A notice that waits for Orca uses no try, so it is never here.
    public static var failedNotices: [EventNotice] {
        guard AutoGitFeature.isEnabled else { return [] }
        let w = AutoGitModel.shared.workflow
        return Events.failed(w.notices, dismissed: w.dismissed)
    }
}

/// A failed event notice as a row of the session window, on the grid of a session row. Rounds adds the insets.
public struct FailedNoticeRowContent: View {
    private let notice: EventNotice
    private let opened: () -> Void
    @Environment(\.openSettings) private var openSettings

    /// - Parameter opened: Rounds closes its session window when Settings opens.
    public init(_ notice: EventNotice, onOpenSettings opened: @escaping () -> Void = {}) {
        self.notice = notice
        self.opened = opened
    }

    public var body: some View {
        let capMiddle = NSFont.preferredFont(forTextStyle: .body).capHeight / 2
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Color.clear.frame(width: 8, height: 1)
            Image(systemName: "exclamationmark.triangle").font(.caption.weight(.semibold)).foregroundStyle(.red)
                .frame(width: 18)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(notice.lastCallTitle).lineLimit(1)
                Text(notice.lastCallDetail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.xs) {
                    Button("Send Again") { AutoGitModel.shared.workflow.sendAgain([notice]) }
                    Button("Dismiss") { AutoGitModel.shared.workflow.dismiss(notice) }
                    Button("Settings…") {
                        AutoGitFeature.selectSettingsPage(notice.payload.kind == .review ? .autoApprove : .workflow)
                        openSettings()
                        opened()
                    }
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(notice.at, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Failed notice, \(notice.lastCallTitle), \(notice.lastCallDetail)")
    }
}

/// A pull request that needs the user, as the content of a row of the session window (spec 5.2), on the grid of a
/// session row: the mark in the dot column, the pull request symbol in the icon column, then the text and the age. The
/// mark, the text and the age are the parts of a My PRs row (`RowMarkView`, `PRRowText`, `PRRowTime`), so one pull
/// request looks the same in both places (D55). Rounds adds the insets, the hover fill and the click.
public struct PullRequestRowContent: View {
    private let row: PRRow

    public init(_ row: PRRow) { self.row = row }

    public var body: some View {
        // The mark and the symbol centre on the middle of the title's capitals, as the dot of a session row does.
        let capMiddle = NSFont.preferredFont(forTextStyle: .body).capHeight / 2
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RowMarkView(mark: row.mark)
                .frame(width: 8)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            Image(systemName: "arrow.triangle.pull").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 18)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            PRRowText(row: row)
            if let time = row.time { PRRowTime(time: time).fixedSize() }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pull request, \(row.mark.name), \(row.title), \(row.subtitle), \(row.reasons.map(\.text).joined(separator: ", "))")
    }
}

/// The status row, the one foot line of the session window while House Rules is on (ATT-3, D53): the state and the last
/// pass with Start or Stop (`AutoGitStateLine`), My PRs, then the menu of the other commands. A click on the text opens
/// Activity, where the last pass is in full. Rounds puts its Settings button after it.
public struct AutoGitStatusRow: View {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false
    @Environment(\.openWindow) private var openWindow
    /// Rounds closes its session window when a command opens the Pull Requests window.
    private let opened: () -> Void

    public init(onOpenWindow opened: @escaping () -> Void = {}) { self.opened = opened }

    public var body: some View {
        // Demo mode reads no setting.
        if Demo.isOn ? Demo.showsAutoGit : stored {
            content(AutoGitModel.shared)
        }
    }

    private func content(_ model: AutoGitModel) -> some View {
        let status = model.statusLine
        // No gh or no gh login: a pass would fail, so it does not start.
        let blocked = model.prs.github?.blocksJob ?? false
        return HStack(spacing: Space.xs) {
            AutoGitStateLine(model: model, layout: .line, opened: opened) { show(.activity, model) }
                .help("\(status.state). \(status.next.map { "\($0). " } ?? "")\(status.last). Click to open Activity.")
            Button(Page.myPRs.title, systemImage: Page.myPRs.symbol) { show(.myPRs, model) }
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .help("Open My PRs in the Pull Requests window.")
            Menu {
                Button("Run Now") { model.runNow() }.disabled(!model.isOn || model.passRunning || blocked)
                Button("Dry Run") {
                    model.runDryRun(openWindow)
                    opened()
                }
                .disabled(model.dryRun.running)
                Divider()
                ForEach(Page.allCases) { page in Button(page.title) { show(page, model) } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More House Rules commands")
            .accessibilityLabel("More House Rules commands")
        }
        .controlSize(.small)
    }

    private func show(_ page: Page, _ model: AutoGitModel) {
        model.show(page, openWindow)
        opened()
    }
}
