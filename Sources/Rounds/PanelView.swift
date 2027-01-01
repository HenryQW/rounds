import AutoGit
import AutoGitCore
import AppKit
import RoundsCore
import RoundsUI
import SwiftUI

/// One look per standard state (GLOSSARY.md): filled for states that want the user (orange, red, green), a ring once
/// seen and for quiet ones, a dashed ring when the live state is unknown.
struct StatusDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: SessionStatus
    /// A session in Your Turn that the user opened since is a ring, not a filled dot.
    var seen = false

    var body: some View {
        switch status.state {
        case .needsInput: dot(seen ? "circle" : "circle.fill", .orange)
        case .failed: dot(seen ? "circle" : "circle.fill", .red)
        case .working: dot("circle.fill", .blue).symbolEffect(.pulse, isActive: !reduceMotion && PanelController.shared.state.shown)
        case .background: dot("circle", .blue)
        // A result waiting in Last Call is green like the pill; once opened, or out of Last Call, it is a grey ring.
        case .ready, .finished, .stopped: status.group == .yourTurn && !seen ? dot("circle.fill", .green) : dot("circle", .gray)
        case .offline: dot("circle.dashed", .gray)
        }
    }

    /// An 8 pt column whatever the glyph's own width, so the icon and the title land on the grid (spec 5.2).
    private func dot(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(color).frame(width: 8)
    }
}

/// A small glass for live work (spec 5.2) that fills and empties while the agent works: it fills to 80 % in 70 % of a
/// pour, stays full, and empties to 10 %. The seed picks the speed (2.4 to 3.2 s a pour) and the start, so glasses
/// never fill in step; the same seed keeps the same glass. Two-thirds full and still with Reduce Motion. Blue in a grey
/// outline, or white on a selected row.
struct PourGlass: View {
    let seed: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.backgroundProminence) private var prominence

    /// A tumbler: wide at the rim, narrow at the base.
    struct Glass: Shape {
        func path(in r: CGRect) -> Path {
            let inset = r.width * 0.12
            return Path { $0.addLines([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                                       CGPoint(x: r.maxX - inset, y: r.maxY), CGPoint(x: r.minX + inset, y: r.maxY)]); $0.closeSubpath() }
        }
    }

    /// The level (0...1) at `t`, a part of one pour (0..<1).
    static func level(_ t: Double) -> CGFloat {
        let ease = { (x: Double) in x * x * (3 - 2 * x) }
        return 0.1 + 0.7 * (t < 0.7 ? ease(t / 0.7) : t < 0.85 ? 1 : 1 - ease((t - 0.85) / 0.15))
    }

    /// A number in 0..<1 from a seed and an index (SplitMix64).
    private static func unit(_ seed: Int, _ i: Int) -> Double {
        var z = UInt64(bitPattern: Int64(seed)) &+ UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }

    private func glass(_ level: CGFloat) -> some View {
        let selected = prominence == .increased
        return (selected ? Color.white : .blue).scaleEffect(x: 1, y: level, anchor: .bottom)
            .clipShape(Glass())
            .overlay(Glass().stroke(selected ? .white : .secondary, lineWidth: 1))
    }

    var body: some View {
        Group {
            if reduceMotion {
                glass(0.66)
            } else {
                let period = 2.4 + 0.8 * Self.unit(seed, 1), start = 100 * Self.unit(seed, 2)
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !PanelController.shared.state.shown)) { context in
                    let t = (context.date.timeIntervalSinceReferenceDate + start) / period
                    glass(Self.level(t - t.rounded(.down)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A broken glass for a failure (spec 5.2): a tumbler whose rim lost a shard. `broken` runs the break from 0 (whole) to
/// 1: a crack runs down from the rim in the first half, and the shard tips off in the second. Still on a row (only live
/// work moves there); the failed pill shakes it and breaks it as it peeks. Red, or white on a selected row; `color` sets
/// it on the pill.
struct BrokenGlass: View {
    var broken = 1.0
    var color: Color = .red
    var lineWidth: CGFloat = 1
    @Environment(\.backgroundProminence) private var prominence

    /// Lines through points of the glass's unit square: a tumbler 12 % narrower at the base; the shard is the right of
    /// the rim, down to 35 % of the right side.
    private struct Lines: Shape {
        let points: [CGPoint]
        func path(in r: CGRect) -> Path {
            Path { $0.addLines(points.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }) }
        }
    }
    static let outline = [CGPoint(x: 0.7, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 0.12, y: 1), CGPoint(x: 0.88, y: 1), CGPoint(x: 0.958, y: 0.35)]
    static let crack = [CGPoint(x: 0.7, y: 0), CGPoint(x: 0.75, y: 0.2), CGPoint(x: 0.6, y: 0.5), CGPoint(x: 0.68, y: 0.8)]
    static let split = [CGPoint(x: 0.75, y: 0.2), CGPoint(x: 0.958, y: 0.35)]
    static let shard = [CGPoint(x: 0.7, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.958, y: 0.35), CGPoint(x: 0.75, y: 0.2), CGPoint(x: 0.7, y: 0)]

    var body: some View {
        let ink = prominence == .increased ? Color.white : color
        let crack = min(broken * 2, 1), fall = max(broken * 2 - 1, 0)
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        ZStack {
            Lines(points: Self.outline).stroke(ink, style: style)
            Lines(points: Self.crack).trim(from: 0, to: crack).stroke(ink, style: style)
            Lines(points: Self.split).trim(from: 0, to: crack).stroke(ink, style: style)
            // Whole, the shard's own break line is hidden, so the rim reads as one line.
            Lines(points: Array(Self.shard.prefix(fall > 0 ? 5 : 3))).stroke(ink, style: style)
                // A small tip, so the glass keeps about the width of the pour glass.
                .rotationEffect(.degrees(15 * fall), anchor: UnitPoint(x: 0.96, y: 0.35))
                .offset(x: 0.5 * fall, y: 2.5 * fall)
        }
        .accessibilityHidden(true)
    }
}

extension Color {
    /// The Rounds blue (#0A6BDB): the app icon, the running pill and "Another Round?". White on it keeps about 5:1.
    static let roundsBlue = Color(red: 0.04, green: 0.42, blue: 0.86)
}

/// An Orca chat that did not open here, else a session data error, in the foot of the window (spec 6). A source that is
/// off is a choice of the user, not an error.
struct DrawerNotice: View {
    let model: AppModel

    var body: some View {
        if let notice = model.openNotice ?? model.banner.map({ OpenNotice(text: $0, kind: .failed) }) {
            // The limit keeps the smallest height of the window small: with no width, each letter would have its own line.
            NoteLine(notice.text, notice.kind, font: .caption).lineLimit(3).help(notice.text)
        }
    }
}

/// The session window's content: one section per project, a status filter and search in the toolbar; actions are in
/// the row menu. Session details are read in Claude. The rows are a plain stack in a scroll view, so SwiftUI knows
/// their real height and the window fits it (spec 5.7).
struct PanelView: View {
    @Bindable var model: AppModel
    @Bindable var state: PanelState
    let controller: PanelController
    @FocusState private var searchFocused: Bool
    /// House Rules (spec 8) is off until the user turns it on. Demo mode reads no setting.
    @AppStorage(AutoGitFeature.enabledKey) private var autoGitStored = false
    private var autoGit: Bool { Demo.isOn ? AutoGitFeature.isEnabled : autoGitStored }
    private static let pullRequestsId = "pull-requests", noticesId = "failed-notices"

    /// Three left edges on a 4 pt grid (spec 5.2): 16 for the bars, the section icon and the chevron; 40 for the section
    /// name and the row dot under it; 82 for the row title, where children start. Fills start 8 from the window edge.
    /// A top-level row's chevron column: the chevron of a parent row, empty on other rows, so the titles line up.
    static let disclosureWidth: CGFloat = 16, disclosureSpacing: CGFloat = 8
    /// From a top-level row's leading edge to its title: child rows and task lines start there.
    static let childInset = disclosureWidth + disclosureSpacing + ContextRow.titleInset

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy (at most about 100 rows): every row is laid out, so the height is real.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(controller.sections()) { section($0) }
                    noticeSection
                    pullRequestSection
                    // In the content, not an overlay, so the window fits it: an overlay got what the bars left of the
                    // minimum height, and showed only a scroll bar.
                    if anotherRound {
                        AnotherRound(model: model, state: state, controller: controller).padding(.vertical, 24)
                    } else if model.loaded && controller.sections().isEmpty && shownPullRequests.isEmpty && shownNotices.isEmpty {
                        ContentUnavailableView(emptyTitle, systemImage: "spigot").padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(state.windowAtMaxHeight ? .automatic : .never)
            // The rows and the bars around them (the scroll view's insets): the height the window fits.
            .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentSize.height, $0.contentInsets.top, $0.contentInsets.bottom] } action: { old, parts in
                let height = parts.reduce(0, +)
                frameLog.debug("content \(old.reduce(0, +), privacy: .public) -> \(height, privacy: .public) list=\(parts[0], privacy: .public) top=\(parts[1], privacy: .public) bottom=\(parts[2], privacy: .public) rows=\(controller.visibleRows().count) yourTurn=\(model.groups.yourTurn.count) filter=\(state.filter.rawValue, privacy: .public) query=\(model.query.count)")
                state.contentHeight = height
                EdgeDrawer.shared.fitSoon()
            }
            // ↑ and ↓ move the selection (PanelController.handle); the selected row scrolls into view.
            .onChange(of: state.selectedId) { _, id in if let id { proxy.scrollTo(id) } }
        }
        // The toolbar search field takes the free toolbar width, so the filter sits in a bar below it (like Finder's search scopes).
        .safeAreaInset(edge: .top, spacing: 0) {
            FilterBar(model: model, state: state, controller: controller)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        // A bar, not an inset: the list gets a hard scroll edge under it, so rows do not show behind the buttons.
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                // The House Rules line has the place of the brand mark, so a notice goes above the line.
                if autoGit { DrawerNotice(model: model) }
                HStack(alignment: .center, spacing: 8) {
                    if autoGit {
                        // The state and the commands of House Rules (spec 5.2, 8): Rounds has no menu bar item. The
                        // line is as high as the brand mark, so the foot has one height with House Rules on or off.
                        AutoGitStatusRow { controller.close() }.frame(height: 16)
                    } else {
                        // The brand mark: the app icon and name (spec 5.2).
                        Label { Text("Rounds").foregroundStyle(.secondary) } icon: {
                            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 16, height: 16)
                        }
                        .font(.caption)
                        DrawerNotice(model: model)
                        Spacer()
                    }
                    Button { SettingsState.shared.showSettings() } label: { Image(systemName: "gearshape") }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .help("Settings (⌘,)")
                        .accessibilityLabel("Settings")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .navigationTitle("Rounds")
        // The search field takes the toolbar width; the title still names the window in Mission Control.
        .toolbar(removing: .title)
        .searchable(text: $model.query, placement: .toolbar, prompt: "Search Sessions")
        .searchFocused($searchFocused)
        .frame(minWidth: 360)
        .onChange(of: state.focusToken) { searchFocused = true }
        .onChange(of: model.groups) {
            if state.selectedId != nil, controller.row(state.selectedId) == nil { state.selectedId = nil }
        }
    }

    /// Under Last Call, with no session of a shown source in Your Turn, no search and a source on (spec 5.2); starred
    /// rows stay above it.
    private var anotherRound: Bool {
        model.loaded && state.filter == .yourTurn && model.query.isEmpty && !model.newSessionApps.isEmpty
            && !model.allGroups.sessions.contains { $0.status.group == .yourTurn && !state.hiddenSources.contains($0.sourceName) }
            // A pull request that needs the user, and a failed notice, are in Your Turn too.
            && model.pullRequests.isEmpty && model.failedNotices.isEmpty
    }

    /// The user's pull requests that need the user (spec 5.2): one section under the sessions, in All and in Last Call.
    /// A search keeps the ones whose title, repo or number has the text.
    private var shownPullRequests: [PRRow] {
        guard state.filter == .all || state.filter == .yourTurn else { return [] }
        let query = model.query
        return query.isEmpty ? model.pullRequests
            : model.pullRequests.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query) }
    }

    /// The event notices of House Rules with no more tries (EVT-7): one section above the pull requests, in All and in
    /// Last Call.
    private var shownNotices: [EventNotice] {
        guard state.filter == .all || state.filter == .yourTurn else { return [] }
        return model.query.isEmpty ? model.failedNotices : model.failedNotices.filter { $0.lastCallTitle.localizedCaseInsensitiveContains(model.query) }
    }

    @ViewBuilder private var noticeSection: some View {
        let rows = shownNotices
        if !rows.isEmpty {
            sectionHeader(id: Self.noticesId, name: "Bots not told", count: rows.count, help: "Notices to your Orca bots that House Rules could not send") {
                Image(systemName: "paperplane").foregroundStyle(.secondary).frame(width: 16)
            }
            if !state.collapsed.contains(Self.noticesId) {
                ForEach(rows) { notice in
                    FailedNoticeRowContent(notice) { controller.close() }
                        .padding(.leading, Self.disclosureWidth + Self.disclosureSpacing)
                        .rowInsets()
                        .id(notice.id)
                }
            }
        }
    }

    @ViewBuilder private var pullRequestSection: some View {
        let rows = shownPullRequests
        if !rows.isEmpty {
            sectionHeader(id: Self.pullRequestsId, name: "Pull requests", count: rows.count, help: "Your open pull requests that need you, from House Rules") {
                Image(systemName: "arrow.triangle.pull").foregroundStyle(.secondary).frame(width: 16)
            }
            if !state.collapsed.contains(Self.pullRequestsId) { ForEach(rows) { pullRequestRow($0) } }
        }
    }

    /// A pull request row on the grid of a session row. A click opens it on GitHub, with one click or two as for a
    /// session (Settings > General); it has the grey hover fill and is not a part of the keyboard selection.
    private func pullRequestRow(_ row: PRRow) -> some View {
        let open = {
            model.open(row)
            controller.close()
        }
        return PullRequestRowContent(row)
            .padding(.leading, Self.disclosureWidth + Self.disclosureSpacing)
            .rowInsets()
            .contentShape(.rect)
            .onTapGesture { if DrawerSettings.shared.openClicks == 1 { open() } }
            .simultaneousGesture(TapGesture(count: 2).onEnded { if DrawerSettings.shared.openClicks == 2 { open() } })
            .hoverFill(state.hoveredId == row.id)
            .onHover { inside in
                if inside { state.hoveredId = row.id } else if state.hoveredId == row.id { state.hoveredId = nil }
            }
            .contextMenu {
                Button("Open on GitHub", action: open)
                if let url = row.url {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the pull request on GitHub")
            .accessibilityAction(.default, open)
            .id(row.id)
    }

    private var emptyTitle: String {
        if !model.query.isEmpty { return "No Matches" }
        switch state.filter {
        case .all: return "No Sessions"
        case .yourTurn: return "Nothing Needs You"
        case .running: return "Nothing on Tap"
        case .quiet: return "Nothing Served"
        case .older: return "Nothing Aged"
        }
    }

    @ViewBuilder
    private func actions(_ row: SessionRow) -> some View {
        // Shortcuts are shown here; PanelController handles the keys.
        Button(row.openLabel) { controller.open(row) }.keyboardShortcut(.return, modifiers: [])
        Button("Mark as Done") { controller.markDone(row) }.keyboardShortcut("d")
        if row.session?.isStarred == true {
            Text("Starred in Claude")
        } else {
            Button(model.marks.starred.contains(row.id) ? "Unstar" : "Star") { controller.toggleStar(row) }.keyboardShortcut("s")
        }
        Button(model.isHidden(row) ? "Unhide" : "Hide") { controller.toggleHidden(row) }.keyboardShortcut(.delete)
        Divider()
        Button("Why This State…") { controller.explain(row) }.keyboardShortcut("i")
        Divider()
        ForEach(row.pullRequests, id: \.url) { pr in
            Button(pr.openLabel) { NSWorkspace.shared.open(pr.url) }
        }
        ForEach(row.tickets, id: \.url) { ticket in
            Button(ticket.openLabel) { NSWorkspace.shared.open(ticket.url) }
        }
        // The folder of a chat on another Mac is not here.
        if row.orcaChat?.server == nil { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.cwd)]) } }
        if let branch = row.branch {
            Button("Copy Branch Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(branch, forType: .string)
            }
        }
    }

    /// A project's header and, unless it is folded, its rows. A click on the header folds or unfolds the section.
    /// The header of a section: its icon, name and count. A click folds the section.
    private func sectionHeader(id: String, name: String, count: Int, help: String, @ViewBuilder icon: () -> some View) -> some View {
        let folded = state.collapsed.contains(id), hoverId = "section:" + id
        return Button {
            if folded { state.collapsed.remove(id) } else { state.collapsed.insert(id) }
        } label: {
            HStack(spacing: 8) {
                icon()
                // A small tracked label, as section names are taxonomy, not titles.
                Text(name).foregroundStyle(.secondary).tracking(0.4)
                Text("\(count)").foregroundStyle(.tertiary).monospacedDigit()
                Spacer(minLength: 0)
                // As in a sidebar, the chevron shows under the pointer.
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .opacity(state.hoveredControl == hoverId ? 1 : 0)
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .hoverFill(state.hoveredControl == hoverId)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.top, 16)
        .onHover { hover(hoverId, $0) }
        .help(help)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(folded ? "Folded" : "Unfolded")
    }

    @ViewBuilder
    private func section(_ project: ProjectSection) -> some View {
        let folded = state.collapsed.contains(project.id)
        sectionHeader(id: project.id, name: project.name, count: project.rows.count,
                      help: project.id == ProjectSection.starredId ? "Sessions you starred here (⌘S) or in Claude" : project.id) {
            if project.id == ProjectSection.starredId {
                Image(systemName: "star.fill").foregroundStyle(.yellow).frame(width: 16)
            } else {
                Badge.project(project.id, name: project.name, size: 16)
            }
        }
        if !folded {
            ForEach(project.rows) { row in
                if row.isContext {
                    // Under a filter: the parent of the matching children, grey and without a dot; the children start
                    // under its title. It folds with the same chevron as other parent rows.
                    ContextRow(row: row).padding(.leading, Self.disclosureWidth + Self.disclosureSpacing).rowInsets()
                        .overlay(alignment: .leading) { disclosure(row).padding(.leading, 8) }
                } else {
                    rowView(row, subtitle: row.subtitle(folded: !controller.isExpanded(row), label: label(row)))
                }
                ForEach(controller.visibleChildren(row)) { rowView($0, subtitle: label($0), child: true) }
                if !row.isContext && controller.isExpanded(row) {
                    ForEach(Array(row.status.tasks.enumerated()), id: \.offset) {
                        TaskLine(task: $1).childLine().padding(.leading, Self.childInset).rowInsets()
                    }
                }
            }
        }
    }

    /// Under a status filter the filter names the state, so a row says only its detail (spec 5.2).
    private func label(_ row: SessionRow) -> String {
        if state.filter == .all || row.bouncerId != nil || row.countedGroup != row.status.group { return row.status.label }
        return row.status.shortLabel
    }

    private func hover(_ id: String, _ inside: Bool) {
        if inside { state.hoveredControl = id } else if state.hoveredControl == id { state.hoveredControl = nil }
    }

    /// A session row: a click selects it, and opens it with one click to open; a double-click opens it with two. The
    /// selected row has the accent fill of a sidebar selection, the row under the pointer the grey hover fill.
    private func rowView(_ row: SessionRow, subtitle: String, child: Bool = false) -> some View {
        let selected = state.selectedId == row.id, hovered = state.hoveredId == row.id
        let content = SessionRowView(row: row, subtitle: subtitle, icon: !child, state: state)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(row.openLabel)
            .accessibilityAction { controller.open(row) }
        return Group {
            if child {
                content.childLine().padding(.leading, Self.childInset)
            } else {
                content.padding(.leading, Self.disclosureWidth + Self.disclosureSpacing)
            }
        }
        .rowInsets()
        .contentShape(.rect)
        .onTapGesture {
            state.selectedId = row.id
            if DrawerSettings.shared.openClicks == 1 { controller.open(row) }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if DrawerSettings.shared.openClicks == 2 { controller.open(row) } })
        // After the clicks above, so a click on the chevron only folds or unfolds.
        .overlay(alignment: .leading) { if !child { disclosure(row).padding(.leading, 8) } }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .environment(\.backgroundProminence, selected ? .increased : .standard)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(hovered ? 0.08 : 0)))
                .animation(.smooth(duration: 0.15), value: hovered)
        }
        .onHover { inside in
            if inside { state.hoveredId = row.id } else if state.hoveredId == row.id { state.hoveredId = nil }
        }
        .contextMenu { actions(row) }
        .popover(isPresented: Binding { state.why?.row.id == row.id } set: { if !$0, state.why?.row.id == row.id { state.why = nil } },
                 arrowEdge: .bottom) {
            if let why = state.why { WhyThisStateView(why: why) }
        }
        .id(row.id)
    }

    /// The chevron of a row with child sessions or background tasks; other rows keep the column empty.
    @ViewBuilder
    private func disclosure(_ row: SessionRow) -> some View {
        if row.children.isEmpty && row.status.tasks.isEmpty {
            Color.clear.frame(width: Self.disclosureWidth)
        } else {
            let open = controller.isExpanded(row)
            Button {
                if row.isContext {
                    if open { state.foldedContext.insert(row.id) } else { state.foldedContext.remove(row.id) }
                } else if open { state.expanded.remove(row.id) } else { state.expanded.insert(row.id) }
            } label: {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: Self.disclosureWidth, height: 24)
                    .frame(width: Self.disclosureWidth + Self.disclosureSpacing, height: 24, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide Child Sessions" : "Show Child Sessions")
        }
    }
}

/// Under a status filter, the parent of matching children that does not match itself: its icon and title in grey,
/// no dot, not selectable.
struct ContextRow: View {
    /// From a row's leading edge to its title: the dot, the icon and their spacing. Children start there.
    static let titleInset: CGFloat = 8 + 8 + 18 + 8
    let row: SessionRow

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: row.status).hidden()
            Badge.origin(row.sourceName, size: 18).opacity(0.45)
            Text(row.title).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

/// One background task under its session: a symbol for its type and its description, in one line.
struct TaskLine: View {
    let task: RoundsCore.BackgroundTask

    var body: some View {
        Label(task.description.isEmpty ? task.type : task.description, systemImage: symbol)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private var symbol: String {
        switch task.type {
        case "shell": "terminal"
        case "subagent": "person.crop.circle"
        case "workflow": "flowchart"
        default: "gearshape"
        }
    }
}

extension View {
    /// The thin line on the leading side of a parent row's children, under the centre of the parent's origin icon
    /// (18 pt wide, 8 pt before the title).
    func childLine() -> some View {
        overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1).padding(.vertical, -3).offset(x: -17.5) }
    }

    /// The space between a row's edge (its selection and hover fill) and its content, as in a sidebar list.
    fileprivate func rowInsets() -> some View { padding(.horizontal, 8).padding(.vertical, 4) }
}

struct SessionRowView: View {
    /// Direct: in the parent's folder; Isolated: in a folder of its own, by name (spec 5.2).
    private var kind: Text {
        row.isIsolated
            ? Text("\(Image(systemName: "arrow.triangle.branch")) Isolated: \(URL(fileURLWithPath: row.cwd).lastPathComponent)")
            : Text("\(Image(systemName: "folder")) Direct")
    }

    /// The width the time column keeps: a two-digit time in the row's format ("59 min ago").
    private static let widestTime = RowAge.text(.now.addingTimeInterval(-59 * 60))

    let row: SessionRow
    let subtitle: String
    /// Child rows leave out the source icon (their parent shows it) and say if they work in the parent's folder.
    var icon = true
    let state: PanelState

    var body: some View {
        // The dot and the icon centre on the middle of the title's capitals, not on its baseline.
        let capMiddle = NSFont.preferredFont(forTextStyle: .body).capHeight / 2
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(status: row.status, seen: row.isSeen).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            if icon {
                Badge.origin(row.sourceName, size: 18).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    text
                    Spacer(minLength: 4)
                    metadata(capMiddle: capMiddle)
                }
                .frame(minWidth: 300, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    text
                    HStack {
                        Spacer(minLength: 0)
                        metadata(capMiddle: capMiddle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let task = row.session?.scheduledTaskId {
                // A scheduled run: a grey calendar with a clock, so the dot colour still means the state.
                Text("\(Text(Image(systemName: "calendar.badge.clock")).foregroundStyle(.secondary).font(.caption)) \(row.title)")
                    .fontWeight(.medium).lineLimit(1).help("Scheduled: \(task)")
            } else {
                Text(row.title).fontWeight(.medium).lineLimit(1)
            }
            (icon ? Text(subtitle) : Text("\(subtitle) · \(kind)"))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(row.status.state.waits ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metadata(capMiddle: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if row.status.state == .working {
                PourGlass(seed: row.id.hashValue).frame(width: 12, height: 14).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            } else if row.status.state == .failed {
                BrokenGlass().frame(width: 12, height: 14).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            }
            VStack(alignment: .trailing, spacing: 2) {
                // One width for every row's time, so the glasses before it line up (spec 5.2). A longer time still fits.
                ZStack(alignment: .trailing) {
                    Text(Self.widestTime).hidden()
                    Text(RowAge.text(row.status.since))
                }
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                if !row.tickets.isEmpty || !row.pullRequests.isEmpty {
                    HStack(spacing: 8) {
                        if !row.tickets.isEmpty { TicketMark(row: row, state: state) }
                        if !row.pullRequests.isEmpty { PRMark(row: row, state: state) }
                    }
                }
            }
            // The marks are never cut: the title gives way first.
            .fixedSize()
        }
    }
}

/// A mark under a row's time (spec 5.2): a click opens its one link; with more, it shows the hover card (`HoverCard`)
/// at once. It has the grey hover fill, and after 0.6 s on it the card names each item.
private struct RowMark<Content: View>: View {
    let links: [(title: String, url: URL)]
    let hoverId: String
    let row: SessionRow
    let kind: HoverCard.Kind
    let state: PanelState
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if links.count == 1 {
                Button {
                    HoverCard.shared.close()
                    NSWorkspace.shared.open(links[0].url)
                } label: { mark }
                    .buttonStyle(.plain)
            } else {
                // Several links: the click shows the card now, and a click on an item opens it.
                Button { HoverCard.shared.show(hoverId, row: row, kind: kind) } label: { mark }
                    .buttonStyle(.plain)
            }
        }
        .onHover { inside in
            if inside { state.hoveredControl = hoverId } else if state.hoveredControl == hoverId { state.hoveredControl = nil }
            HoverCard.shared.hover(hoverId, row: row, kind: kind, inside: inside)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { HoverCard.shared.frames[hoverId] = $0 }
        // A mark that leaves the list under the pointer gets no hover end.
        .onDisappear { HoverCard.shared.hover(hoverId, row: row, kind: kind, inside: false) }
    }

    private var mark: some View {
        HStack(spacing: 2) { content }
            .font(.caption2.monospaced()).foregroundStyle(.secondary)
            .background {
                // Outside the layout, so the mark stays right-aligned under the time.
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(state.hoveredControl == hoverId ? 0.1 : 0)).padding(-2)
            }
            .contentShape(.rect)
    }
}

/// A row's tickets, under its time before the PR mark (spec 5.2): the first ticket's state symbol and its identifier,
/// and how many more ("BBQ-123 +1"). All grey, as orange and blue mean session states; the shape gives the ticket's
/// state. White on a selected row.
private struct TicketMark: View {
    let row: SessionRow
    let state: PanelState
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let tickets = row.tickets, first = tickets[0]
        RowMark(links: tickets.map { ($0.openLabel, $0.url) }, hoverId: "ticket:" + row.id, row: row, kind: .tickets, state: state) {
            Image(systemName: first.symbol).foregroundStyle(prominence == .increased ? .white : Color(nsColor: .secondaryLabelColor))
            Text(tickets.count == 1 ? first.identifier : first.identifier + " +" + String(tickets.count - 1))
        }
        .accessibilityLabel(tickets.count == 1 ? "Ticket \(first.identifier)" : "\(tickets.count) tickets")
    }
}

/// A row's pull requests, under its time (spec 5.2): the newest PR's symbol, coloured by its GitHub state (green open,
/// purple merged, grey closed), and its number in grey.
private struct PRMark: View {
    let row: SessionRow
    let state: PanelState
    @Environment(\.backgroundProminence) private var prominence

    private var prs: [PullRequestLink] { row.pullRequests }

    var body: some View {
        RowMark(links: prs.map { ($0.openLabel, $0.url) }, hoverId: "pr:" + row.id, row: row, kind: .pullRequests, state: state) {
            symbol
            Text(label)
        }
        .accessibilityLabel(prs.count == 1 ? "Pull request #\(newest.number)" : "\(prs.count) pull requests, newest #\(newest.number)")
    }

    /// The newest PR: the highest number.
    private var newest: PullRequestLink { prs.max { $0.number < $1.number }! }

    /// "#16338", or the newest PR and how many more: "#16340 +1".
    private var label: String {
        let number = "#" + String(newest.number)
        return prs.count == 1 ? number : number + " +" + String(prs.count - 1)
    }

    /// The shape says the state too, so colour is not the only cue. No state: the grey open symbol. White on a selected row.
    private var symbol: some View {
        let (name, color) = pullRequestSymbol(newest.state)
        return Image(systemName: name).foregroundStyle(prominence == .increased ? .white : color)
    }
}

/// A PR's symbol and colour by its GitHub state, for the mark and the hover card: green open, purple merged, grey
/// closed; no state is the grey open symbol.
func pullRequestSymbol(_ state: PullRequestLink.State?) -> (name: String, color: Color) {
    let grey = Color(nsColor: .secondaryLabelColor)
    return switch state {
    case .open: ("arrow.triangle.pull", .green)
    case .merged: ("arrow.triangle.merge", .purple)
    case .closed: ("xmark.circle", grey)
    case nil: ("arrow.triangle.pull", grey)
    }
}

extension PullRequestLink {
    /// "Open PR 16338": the number as digits, with no grouping separator.
    var openLabel: String { "Open PR " + String(number) }
}

extension Ticket {
    /// "Open BBQ-123", "Open #812".
    var openLabel: String { "Open " + identifier }
}

extension SessionRow {
    /// "Question · repo" for a Claude session or Codex thread; "Blocked · pi · repo" for a herdr agent; "Question · bot"
    /// for an Orca chat, and "Question · bot · mini" for one on another Mac. A folded parent row adds its child sessions after the state: "Working · Bash · 1 fork ·
    /// 2 subagents · repo". A Bouncer gives its working Bartenders of all, and their Barbacks, in place of its tool: "Working · 3/4 Bartenders · 5 Barbacks · repo".
    func subtitle(folded: Bool, label: String) -> String {
        let bouncer = folded && hasBartenders
        // `label` is the full label, or under a status filter the detail alone.
        var parts = [!bouncer ? label : label == status.label ? status.state.title : label == status.detail ? nil : label].compactMap { $0 }
        if folded {
            let nouns = children.map(\.childNoun)
            parts += ["fork", "session", "subagent", "Bartender"].compactMap { noun in
                let n = nouns.count { $0 == noun }
                guard n > 0 else { return nil }
                let plural = "\(noun)\(n == 1 ? "" : "s")"
                guard noun == "Bartender" else { return "\(n) \(plural)" }
                let working = children.count { $0.bouncerId != nil && $0.status.state.group == .running }
                return "\(working)/\(n) \(plural)"
            }
            let barbacks = children.reduce(0) { $0 + $1.barbacks }
            if barbacks > 0 { parts.append("\(barbacks) Barback\(barbacks == 1 ? "" : "s")") }
        }
        if let chat = orcaChat { return (parts + [chat.bot] + (chat.server.map { [$0.name] } ?? [])).joined(separator: " · ") }
        if case .herdr(let agent) = source { parts.append(agent.agent) }
        return (parts + [URL(fileURLWithPath: cwd).lastPathComponent]).joined(separator: " · ")
    }

    /// What a child session is to its parent: a fork the user made, a side session, or a subagent.
    private var childNoun: String {
        switch source {
        case .claude(let s): bouncerId != nil ? "Bartender" : s.spawnedFrom?.userFork == true ? "fork" : "session"
        case .pi(let s): s.isDelegate ? "subagent" : "fork"
        case .codex, .herdr, .orca: "subagent"
        }
    }

    var openLabel: String {
        switch source {
        case .claude: bouncerId == nil ? "Open in Claude" : "Open Bouncer in Claude"
        case .codex: "Open in Codex"
        case .herdr: "Open in herdr"
        case .pi: "Open in Terminal"
        case .orca(let chat): "Open in Orca" + (chat.server.map { " on " + $0.name } ?? "")
        }
    }
}
