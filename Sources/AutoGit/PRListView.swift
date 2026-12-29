import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// The state of one list page: search, selection, folds and hover. The window keeps it while the page is closed.
@MainActor @Observable
final class PRListState {
    var query = ""
    /// The selected row's id.
    var selection: String?
    /// Sections whose fold the user changed from the section's default.
    var toggled: Set<String> = []
    /// The fold lines ("Not merged") whose state the user changed from the line's default, by `PRSection.Fold.id`.
    var toggledFolds: Set<String> = []
    /// The row, header or fold line under the pointer, which then shows the grey hover fill.
    var hovered: String?
    /// The mark in a row under the pointer; the row keeps its own hover fill.
    var hoveredMark: String?
    /// The width of the widest time and marks column (`MetadataWidthKey`).
    var metadataWidth: CGFloat = 0
    /// The row whose details show below it (PRS-9); one at a time.
    var openDetails: String?
    /// The list is too narrow for a column of times (the roomy look).
    var narrow = false

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// A search shows every match, so nothing is folded while it runs. Only a pass stays closed: its rows load when it opens.
    func isFolded(_ s: PRSection) -> Bool { !isSearching && s.folded != toggled.contains(s.id) }
    func isOpen(_ fold: PRSection.Fold) -> Bool { (isSearching && fold.passID == nil) || fold.open != toggledFolds.contains(fold.id) }

    /// The rows that show, top to bottom: the arrow keys move through them.
    func visibleRows(_ sections: [PRSection]) -> [PRRow] {
        sections.flatMap { s in isFolded(s) ? [] : s.rows + s.folds.flatMap(visibleRows) }
    }

    private func visibleRows(_ fold: PRSection.Fold) -> [PRRow] {
        isOpen(fold) ? fold.rows + fold.folds.flatMap(visibleRows) : []
    }

    func hover(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }
}

/// A page's own item in the row menu, after Open on GitHub and Copy Link. With a symbol it is also an icon button at
/// the row's trailing end while the pointer is on the row or the row is selected (LST-3); with a shortcut, the key runs
/// it on the selected row.
struct RowCommand: Identifiable {
    let title: String
    var symbol: String?
    var shortcut: KeyboardShortcut?
    /// False keeps the command's slot empty, so each command sits in the same place on every row.
    var available = true
    /// A button with the title at the end of the row, always there (the roomy look).
    var isButton = false
    let action: () -> Void
    var id: String { title }
}

/// The widest time and marks column of the shown rows: every row takes it, so the row buttons line up.
private struct MetadataWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The one list view of My PRs and Activity (D15): the toolbar's title, subtitle and search (the page adds its
/// one primary action), and rows that select (arrow keys), open (Return or double-click), copy their link (Command-C),
/// open in place (Space, PRS-9) and have a row menu. The dense look of My PRs has sections that fold and edges as in
/// Rounds: 16 pt for the chevron, 40 pt for the section name and the row mark, 60 pt for the row title. The roomy look
/// of Activity (`RoomyRowView`, D74) has headings that stay open and lines that fold (`PRSection.Fold`). Fills start 8 pt
/// from the edge.
struct PRListView<Empty: View>: View {
    let title: String
    let subtitle: String
    /// Every section; the view applies `search`.
    let sections: [PRSection]
    private let roomy: Bool
    private let search: ([PRSection], String) -> [PRSection]
    @Bindable var state: PRListState
    private let empty: Empty
    private let commands: (PRRow) -> [RowCommand]
    /// Opens the page that the note of a fold line links to (`PRSection.Fold.noteTarget`).
    private let openNote: (String) -> Void
    /// The user opened this fold line.
    private let opened: (PRSection.Fold) -> Void
    /// The details of an open row, below the row (PRS-9).
    private let details: (PRRow) -> AnyView
    @FocusState private var listFocused: Bool
    @Environment(\.controlActiveState) private var windowState
    @FocusState private var searchFocused: Bool

    init(title: String, subtitle: String, sections: [PRSection], state: PRListState, roomy: Bool = false,
         search: @escaping ([PRSection], String) -> [PRSection] = PRSection.search,
         commands: @escaping (PRRow) -> [RowCommand], openNote: @escaping (String) -> Void = { _ in },
         opened: @escaping (PRSection.Fold) -> Void = { _ in },
         details: @escaping (PRRow) -> AnyView, @ViewBuilder empty: () -> Empty) {
        self.roomy = roomy
        self.search = search
        self.commands = commands
        self.openNote = openNote
        self.opened = opened
        self.details = details
        self.title = title
        self.subtitle = subtitle
        self.sections = sections
        self.state = state
        self.empty = empty()
    }

    var body: some View {
        let shown = search(sections, state.query)
        Group {
            if !shown.isEmpty {
                list(shown)
            } else if !state.isSearching {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView.search(text: state.query)
            }
        }
        // An open row closes when it leaves the list (a refresh, a search or a fold).
        .onChange(of: state.visibleRows(shown).map(\.id), initial: true) { [state] _, ids in
            if let open = state.openDetails, !ids.contains(open) { state.openDetails = nil }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .searchable(text: $state.query, placement: .toolbar, prompt: "Search")
        .modifier(SearchFocus(focused: $searchFocused))
        // Command-F: the search field takes the keyboard focus. A key equivalent in the window comes before the menus.
        .background {
            Button("Find") { searchFocused = true }
                .keyboardShortcut("f")
                .focusable(false)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            // The selected row's commands that have a key (Rerun Failed Jobs, Command-Shift-R), the same way.
            ForEach((selected(shown).map(commands) ?? []).filter { $0.shortcut != nil && $0.available }) { c in
                Button(c.title, action: c.action)
                    .keyboardShortcut(c.shortcut)
                    .focusable(false)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func list(_ shown: [PRSection]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a list holds at most a few hundred rows, and the selection can scroll to any of them.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { s in
                        if roomy { roomySection(s, isFirst: s.id == shown.first?.id) } else { section(s) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            // The Rounds window can be so narrow that a time and a title do not fit side by side.
            .onGeometryChange(for: Bool.self) { $0.size.width < 480 } action: { state.narrow = $0 }
            .onPreferenceChange(MetadataWidthKey.self) { [state] width in MainActor.assumeIsolated { state.metadataWidth = width } }
            .onChange(of: state.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1, shown) }
        .onKeyPress(.upArrow) { move(-1, shown) }
        .onKeyPress(.return) {
            guard let row = selected(shown), row.url != nil else { return .ignored }
            open(row)
            return .handled
        }
        .onKeyPress(.space) {
            guard let row = selected(shown) else { return .ignored }
            toggleDetails(row)
            return .handled
        }
        .onCopyCommand {
            guard let url = selected(shown)?.url else { return [] }
            return [NSItemProvider(object: url.absoluteString as NSString)]
        }
    }

    /// A section's header and, unless it is folded, its rows. A click on the header folds it.
    @ViewBuilder
    private func section(_ s: PRSection) -> some View {
        foldButton(s).padding(.top, 12)
        if !state.isFolded(s) { ForEach(s.rows) { item($0) } }
    }

    /// A row and, when it is open, its details below it, from the title's edge. `inFold`: a smaller row.
    @ViewBuilder
    private func item(_ r: PRRow, inFold: Bool = false) -> some View {
        row(r, inFold: inFold)
        if state.openDetails == r.id {
            details(r)
                .padding(.leading, roomy ? inset + RoomyRowView.textEdge : 52)
                .padding(.trailing, roomy ? inset : 8)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .id(r.id + " details")
        }
    }

    /// A note that is a link ("Auto Review is off" opens Auto Review), beside a fold button and not in it.
    private func noteLink(_ note: String, id: String, open: @escaping () -> Void) -> some View {
        let hoverID = "note " + id
        return Button(note, action: open)
            .buttonStyle(.link)
            .font(.callout)
            .fixedSize()
            .background {
                // Outside the layout, so the link stays aligned with the title.
                RoundedRectangle(cornerRadius: Radius.chip).fill(Color.primary.opacity(state.hovered == hoverID ? Fill.hover : 0)).padding(-2)
            }
            .onHover { state.hover(hoverID, $0) }
            .help("Open its Settings page")
    }

    /// The fold button of a dense section: the chevron, the title and the count.
    private func foldButton(_ s: PRSection) -> some View {
        let folded = state.isFolded(s), hoverID = "section " + s.id
        return Button {
            state.toggled.formSymmetricDifference([s.id])
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(folded ? 0 : 90)).frame(width: 16)
                Text(s.title).sectionLabel()
                if let count = s.count { Text("\(count)").monospacedDigit() }
                Spacer(minLength: 8)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .hoverFill(state.hovered == hoverID)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { state.hover(hoverID, $0) }
        .help(folded ? "Show the rows" : "Hide the rows")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([s.title, s.count.map(String.init)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(folded ? "Folded" : "Unfolded")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityAction { state.toggled.formSymmetricDifference([s.id]) }
    }

    // MARK: The roomy look

    /// From the edge of a fill to the row mark, so the mark is 24 pt from the edge of the list, and 16 pt when narrow.
    private var inset: CGFloat { state.narrow ? Space.xs : Space.md }

    /// A heading, its rows and its fold lines. It has no fold of its own.
    @ViewBuilder
    private func roomySection(_ s: PRSection, isFirst: Bool) -> some View {
        Flow(spacing: Space.sm, lineSpacing: 2) {
            Text(s.title).font(.title3.weight(.semibold))
            if let note = s.note { Text(note).font(.callout).foregroundStyle(Color.quiet).padding(.top, 3) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, inset)
        .padding(.top, isFirst ? Space.sm : 28)
        .padding(.bottom, Space.xxs)
        ForEach(s.rows) { item($0) }
        if !s.folds.isEmpty { foldLines(s.folds, nested: false).padding(.top, s.rows.isEmpty ? 0 : Space.xs) }
        if let footnote = s.footnote { self.footnote(footnote) }
    }

    /// Each line and, when it is open, its rows on its own grid and then the lines in it, one step to the right.
    private func foldLines(_ folds: [PRSection.Fold], nested: Bool) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            ForEach(folds) { fold in
                // A search shows every match, so the line would do nothing and count rows that do not show.
                if !state.isSearching || fold.passID != nil { foldLine(fold, nested: nested) }
                if state.isOpen(fold) {
                    if let problem = fold.problem {
                        Text(problem).font(.callout).foregroundStyle(RowMark.Tone.failed.textColor).textSelection(.enabled)
                            .padding(.leading, inset + RoomyRowView.textEdge).padding(.vertical, Space.xxs)
                    }
                    ForEach(fold.rows) { item($0, inFold: true) }
                    foldLines(fold.folds, nested: true).padding(.leading, state.isSearching ? 0 : RoomyRowView.textEdge)
                }
            }
        })
    }

    /// The line, and its note as a link at its end (a dry run's "Auto Review is off"), beside the button and not in it.
    @ViewBuilder
    private func foldLine(_ fold: PRSection.Fold, nested: Bool) -> some View {
        if let note = fold.note, let target = fold.noteTarget {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                foldLineButton(fold, nested: nested)
                noteLink(note, id: fold.id) { openNote(target) }.padding(.trailing, inset)
            }
        } else {
            foldLineButton(fold, nested: nested)
        }
    }

    /// A click shows or hides what is in the line.
    private func foldLineButton(_ fold: PRSection.Fold, nested: Bool) -> some View {
        let open = state.isOpen(fold), hoverID = "fold " + fold.id
        let isGroup = nested && fold.passID == nil
        let counts = fold.counts.map { "\($0.number) \($0.label)" }, note = fold.noteTarget == nil ? fold.note : nil
        return Button {
            state.toggledFolds.formSymmetricDifference([fold.id])
            if !open { opened(fold) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: RoomyRowView.markWidth)
                if fold.passID != nil {
                    Flow(spacing: Space.md, lineSpacing: 2) {
                        // One width, so what the passes did is a column.
                        Text(fold.label).monospacedDigit().frame(minWidth: 130, alignment: .leading)
                        Text(([note].compactMap { $0 } + counts).joined(separator: ", ")).foregroundStyle(.primary)
                    }
                } else if isGroup {
                    HStack(spacing: Space.xs) {
                        Text(fold.label).fontWeight(.medium).foregroundStyle(.primary)
                        Text("\(fold.rows.count)").monospacedDigit()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(fold.label)
                        // Each number stays with its words.
                        if !counts.isEmpty { Flow(spacing: Space.md, lineSpacing: 5) { ForEach(counts, id: \.self) { Text($0) } } }
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .foregroundStyle(Color.quiet)
            .padding(.horizontal, inset)
            .padding(.vertical, nested ? 5 : Space.xs)
            .hoverFill(state.hovered == hoverID)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { state.hover(hoverID, $0) }
        .accessibilityLabel(([fold.label, isGroup ? "\(fold.rows.count)" : note].compactMap { $0 } + counts).joined(separator: ", "))
        .accessibilityValue(open ? "Open" : "Closed")
    }

    /// A section's footnote: plain grey text under its rows. Only a dry run has one, so the symbol is the eye of the Dry
    /// Run button.
    private func footnote(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Image(systemName: "eye").frame(width: RoomyRowView.markWidth)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(Color.quiet)
        .padding(.horizontal, inset)
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    /// A row: a click selects it, a double-click opens it. Selection is the accent fill; hover is the grey fill.
    private func row(_ row: PRRow, inFold: Bool) -> some View {
        let selected = state.selection == row.id, hovered = state.hovered == row.id
        let active = windowState != .inactive || Demo.activeRows
        let accented = selected && active
        return rowContent(row, inFold: inFold)
            .foregroundStyle(accented ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .environment(\.backgroundProminence, accented ? .increased : .standard)
            .background(accented ? AnyShapeStyle(Color.accentColor)
                        : selected ? AnyShapeStyle(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                        // No hover fill in a window that is not active: it would look like the grey selection.
                        : AnyShapeStyle(Color.primary.opacity(hovered && active ? Fill.hover : 0)),
                        in: .rect(cornerRadius: Radius.row))
            .contentShape(.rect)
            .onTapGesture {
                state.selection = row.id
                listFocused = true
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { open(row) })
            .onHover { state.hover(row.id, $0) }
            .contextMenu { menu(row) }
            .accessibilityElement(children: .ignore)
            // The status of a roomy row has the name of its mark.
            .accessibilityLabel(row.status == nil ? "\(row.mark.name), \(row.title)" : row.title)
            .accessibilityValue(roomy ? RoomyRowView.spoken(row) : Self.accessibilityValue(row))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open(row) }
            .accessibilityActions { menu(row) }
            .id(row.id)
    }

    @ViewBuilder private func rowContent(_ row: PRRow, inFold: Bool) -> some View {
        if roomy {
            RoomyRowView(row: row, small: inFold, narrow: state.narrow, commands: commands(row).filter { $0.isButton && $0.available })
                .padding(.horizontal, inset)
                .padding(.vertical, inFold ? 5 : 9)
        } else {
            PRRowView(row: row, state: state, commands: commands(row).filter { $0.symbol != nil })
                .padding(.leading, 24)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
    }

    /// The subtitle, the reasons and the approvals, as the row reads them to VoiceOver.
    private static func accessibilityValue(_ row: PRRow) -> String {
        let approvals = row.approvals.map { "\($0) approvals" + (row.approved ? ", approved" : "") }
        let reasons = row.progress ?? (row.reasons.isEmpty ? nil : row.reasons.map(\.text).joined(separator: ", "))
        return [row.subtitle, reasons, approvals].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The row menu. Return, Space and Command-C work on the selected row without it.
    @ViewBuilder
    private func menu(_ row: PRRow) -> some View {
        if let url = row.url {
            Button("Open on GitHub") { NSWorkspace.shared.open(url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        Button(state.openDetails == row.id ? "Hide Details" : "Show Details") { toggleDetails(row) }
            .keyboardShortcut(.space, modifiers: [])
        ForEach(row.issues, id: \.key) { issue in
            Button("Open \(issue.key) in Linear") { NSWorkspace.shared.open(issue.url) }
        }
        let own = commands(row).filter(\.available)
        if !own.isEmpty {
            Divider()
            ForEach(own) { c in Button(c.title, action: c.action).keyboardShortcut(c.shortcut) }
        }
    }

    private func selected(_ shown: [PRSection]) -> PRRow? {
        state.visibleRows(shown).first { $0.id == state.selection }
    }

    private func open(_ row: PRRow) {
        if let url = row.url { NSWorkspace.shared.open(url) }
    }

    /// Opens or closes a row's details; the row becomes the selected row, so Space then closes it.
    private func toggleDetails(_ row: PRRow) {
        state.selection = row.id
        state.openDetails = state.openDetails == row.id ? nil : row.id
    }

    /// Down from no selection picks the first row; up picks the last.
    private func move(_ step: Int, _ shown: [PRSection]) -> KeyPress.Result {
        let rows = state.visibleRows(shown)
        guard !rows.isEmpty else { return .ignored }
        let next = rows.firstIndex { $0.id == state.selection }.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
        state.selection = rows[min(max(next, 0), rows.count - 1)].id
        return .handled
    }
}

/// `searchFocused` is new in macOS 15; on macOS 14 Command-F does nothing.
private struct SearchFocus: ViewModifier {
    let focused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.searchFocused(focused) } else { content }
    }
}

/// A row's state mark (LST-2, PRS-2): one symbol, size and colour for a state in every list and in the session window
/// of Rounds (D55). The caller gives it its column. White in a selected row; the tooltip names the state.
struct RowMarkView: View {
    let mark: RowMark
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: mark.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(prominence == .increased ? .white : mark.tone.color)
            // A symbol wider than the 12 pt column (Skipped) shrinks to fit, so it never pushes into the title.
            .scaleEffect(Self.fit(mark.symbol))
            .help(mark.name)
    }

    /// The scale that fits a mark in 12 pt at its caption size: 1 for every symbol that already fits.
    private static func fit(_ symbol: String) -> CGFloat {
        let config = NSImage.SymbolConfiguration(pointSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
        let width = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)?.size.width ?? 0
        return width > 12 ? 12 / width : 1
    }
}

/// The text of a row, the same code in every list and in the session window of Rounds (D55): the title (body, medium),
/// then the subtitle (caption, secondary) with the reasons as chips, or with the action that runs.
/// The reasons follow the subtitle when all fit on its line, else they wrap on the lines under it, each in full (D66).
struct PRRowText: View {
    let row: PRRow
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .fontWeight(.medium)
                .lineLimit(1)
                .foregroundStyle(row.dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            if let progress = row.progress {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    subtitle
                    ProgressChip(text: progress)
                }
            } else if !row.subtitle.isEmpty || !row.reasons.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        subtitle
                        ForEach(row.reasons, id: \.text) { ChipView(chip: $0) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        subtitle
                        if !row.reasons.isEmpty {
                            // A chip wider than the row is cut; its tooltip keeps the full text.
                            Flow(spacing: 6) { ForEach(row.reasons, id: \.text) { ChipView(chip: $0).help($0.text) } }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var subtitle: some View {
        if !row.subtitle.isEmpty {
            Text(row.subtitle)
                .font(.caption)
                .foregroundStyle(prominence.quiet)
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                // The repo and number stay whole.
                .layoutPriority(1)
        }
    }
}

/// The time at the end of a row, the same code in every list and in the session window of Rounds (D55): the age of a PR
/// in the format of a session row ("25 min ago", `RowAge`), or the time of day of an action; caption2, monospaced.
struct PRRowTime: View {
    let time: RowTime
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Text(time.text).font(.caption2.monospaced()).foregroundStyle(prominence.quiet)
    }
}

extension RowTime {
    var text: String {
        switch self {
        case .age(let date): RowAge.text(date)
        case .clock(let date): date.formatted(date: .omitted, time: .shortened)
        }
    }
}

extension BackgroundProminence {
    /// Secondary text. On the accent fill of a selected row, `.secondary` blends with the blue; white at 85 % stays
    /// readable (LST-2).
    var quiet: AnyShapeStyle {
        self == .increased ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary)
    }
}

/// Rounds row anatomy: the mark (`RowMarkView`), the title and the subtitle (`PRRowText`), then the time (`PRRowTime`)
/// and the grey marks under it. At narrow widths the time and the marks move under the text, in one line.
/// The commands with a symbol show as icon buttons at the end of the text while the pointer is on the row or the row is
/// selected; the text gives them room, so the time keeps its column.
struct PRRowView: View {
    let row: PRRow
    let state: PRListState
    var commands: [RowCommand] = []
    @Environment(\.backgroundProminence) private var prominence

    private var quiet: AnyShapeStyle { prominence.quiet }

    /// A row whose action runs (NTF-2) shows no buttons.
    private var showsCommands: Bool {
        row.progress == nil && commands.contains(where: \.available) && (state.hovered == row.id || state.selection == row.id)
    }

    var body: some View {
        // The mark centres on the middle of the title's capitals, not on its baseline.
        let capMiddle = NSFont.preferredFont(forTextStyle: .body).capHeight / 2
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RowMarkView(mark: row.mark)
                .frame(width: 12)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capMiddle }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    text
                    Spacer(minLength: 4)
                    metadata
                }
                // ViewThatFits measures the ideal width, and a title's ideal width is all of its text: without an ideal width
                // here, a long title would take the narrow layout in a wide window, and its buttons would leave their slots.
                .frame(minWidth: 300, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    text
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        time
                        marks
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var text: some View {
        PRRowText(row: row)
        // The text keeps its width when the buttons show (no new line breaks or cuts on hover): it fades out under them.
        .mask {
            GeometryReader { g in
                // 20 pt a button and 4 pt between them, from the first slot that shows a button, then 16 pt of fade.
                let slots = showsCommands ? commands.count - (commands.firstIndex(where: \.available) ?? commands.count) : 0
                let buttons = CGFloat(slots * 24), width = max(g.size.width, 1)
                LinearGradient(stops: [.init(color: .black, location: max(0, (width - buttons - 16) / width)),
                                       .init(color: buttons > 0 ? .clear : .black, location: max(0, (width - buttons) / width))],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .overlay(alignment: .trailing) {
            if showsCommands {
                HStack(spacing: 4) {
                    ForEach(commands) { c in
                        if let symbol = c.symbol, c.available {
                            RowCommandButton(command: c, symbol: symbol, hoverID: row.id + " " + c.title, state: state)
                        } else {
                            Color.clear.frame(width: 20, height: 20).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    private var metadata: some View {
        VStack(alignment: .trailing, spacing: 2) {
            time
            marks
        }
        // The marks are never cut: the title gives way first.
        .fixedSize()
        .background { GeometryReader { Color.clear.preference(key: MetadataWidthKey.self, value: $0.size.width) } }
        .frame(minWidth: state.metadataWidth, alignment: .trailing)
    }

    @ViewBuilder private var time: some View {
        if let time = row.time { PRRowTime(time: time) }
    }

    @ViewBuilder private var marks: some View {
        if row.approvals != nil || !row.issues.isEmpty {
            HStack(spacing: 8) {
                if let n = row.approvals {
                    HStack(spacing: 2) {
                        Image(systemName: "checkmark")
                        Text("\(n)")
                    }
                    // Green when the review decision is APPROVED (LST-2); white in a selected row.
                    .foregroundStyle(row.approved && prominence != .increased ? AnyShapeStyle(RowMark.Tone.ready.textColor) : quiet)
                    .help(row.approved ? "Approvals, approved" : "Approvals")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(n) approvals" + (row.approved ? ", approved" : ""))
                }
                ForEach(row.issues, id: \.key) { IssueMark(issue: $0, hoverID: row.id + " " + $0.key, state: state) }
            }
            .font(.caption2.monospaced())
            .foregroundStyle(quiet)
        }
    }
}

/// A Linear key under a row's time: grey text with the grey hover fill; a click opens the issue.
private struct IssueMark: View {
    let issue: IssueLink
    let hoverID: String
    let state: PRListState

    var body: some View {
        Button(issue.key) { NSWorkspace.shared.open(issue.url) }
            .buttonStyle(.plain)
            .background {
                // Outside the layout, so the mark stays aligned under the time.
                RoundedRectangle(cornerRadius: Radius.chip).fill(Color.primary.opacity(state.hoveredMark == hoverID ? Fill.hover : 0)).padding(-2)
            }
            .onHover { inside in
                if inside { state.hoveredMark = hoverID } else if state.hoveredMark == hoverID { state.hoveredMark = nil }
            }
            .help("Open \(issue.key) in Linear")
            .accessibilityLabel("Linear issue \(issue.key)")
    }
}

/// A row command as an icon button (LST-3): the grey hover fill, its title as the tooltip and the VoiceOver name.
private struct RowCommandButton: View {
    let command: RowCommand
    let symbol: String
    let hoverID: String
    let state: PRListState

    var body: some View {
        Button(action: command.action) {
            Image(systemName: symbol)
                .frame(width: 20, height: 20)
                .hoverFill(state.hoveredMark == hoverID, radius: Radius.chip)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { state.hoveredMark = hoverID } else if state.hoveredMark == hoverID { state.hoveredMark = nil }
        }
        .help(command.title)
        .accessibilityLabel(command.title)
    }
}

/// A row action that runs now (NTF-2): a small spinner and the text in a blue chip, as a running reason (LST-4).
private struct ProgressChip: View {
    let text: String
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        HStack(spacing: 4) {
            ProgressView().controlSize(.mini)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(RowMark.Tone.running.textColor))
        .padding(.horizontal, 5)
        .background(selected ? Color.white.opacity(0.2) : RowMark.Tone.running.color.opacity(0.15), in: .rect(cornerRadius: Radius.chip))
        .fixedSize()
    }
}

/// A reason as a chip (LST-4): caption, semibold, the tone's text colour on the tone at 15 %. A grey
/// chip is quiet: the secondary colour and no fill, because waiting is normal. In a selected row (accent fill) the text
/// is white on white at 20 %.
struct ChipView: View {
    let chip: Chip
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased, quiet = chip.tone == .muted
        Text(chip.text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(selected ? AnyShapeStyle(.white) : quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(chip.tone.textColor))
            .padding(.horizontal, quiet ? 0 : 5)
            .background(quiet ? Color.clear : selected ? Color.white.opacity(0.2) : chip.tone.color.opacity(0.15), in: .rect(cornerRadius: Radius.chip))
    }
}

extension RowMark.Tone {
    /// The Rounds colour roles (DESIGN.md P4), for marks.
    var color: Color { Color(nsColor: nsColor) }

    var nsColor: NSColor {
        switch self {
        case .running: .systemBlue
        case .ready: .systemGreen
        case .failed: .systemRed
        case .needsUser: .systemOrange
        case .muted: .secondaryLabelColor
        case .merged: .systemPurple
        case .waits: .systemYellow
        }
    }

    /// The role colour for small text on its chip (`Color.readable`). Yellow needs more black to reach 4.5:1.
    var textColor: Color { self == .waits ? Color.readable(nsColor, light: 0.58, dark: 0.10) : Color.readable(nsColor) }
}
