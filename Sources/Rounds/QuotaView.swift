import Combine
import Observation
import RoundsCore
import RoundsUI
import SwiftUI

/// The folds, the selection and the hover of the AI Quota page, and its connection sheet. The window keeps it while the page is closed.
@MainActor @Observable
final class QuotaPageState {
    /// The services whose section is folded.
    var folded: Set<String> = []
    /// The row or the heading under the pointer.
    var hovered: String?
    var selection: QuotaAccount.ID?
    /// The hidden accounts are in the list too.
    private(set) var showsHidden = false
    /// Not known before the first layout.
    var width = CGFloat.infinity
    /// A refresh that the user started runs.
    var refreshing = false
    /// False while the window is minimized or the app is hidden.
    var windowShows = true
    var sheet = false
    var address = ""
    /// Cleared at any close: the saved key is only in the Keychain.
    var key = ""
    var error: String?

    func openSheet(_ address: MagpieAddress?) {
        (self.address, key, error, sheet) = (address?.url.absoluteString ?? "", "", nil, true)
    }

    func closeSheet() { (key, error, sheet) = ("", nil, false) }

    /// The rows in the list, top to bottom: the arrow keys move through them.
    func rows(_ sections: [QuotaSection]) -> [QuotaAccount] {
        sections.flatMap { folded.contains($0.id) ? [] : showsHidden ? $0.accounts : $0.shown }
    }

    func selected(_ sections: [QuotaSection]) -> QuotaAccount? { rows(sections).first { $0.id == selection } }

    /// Down from no selection picks the first row; up picks the last.
    func move(_ step: Int, _ sections: [QuotaSection]) {
        let rows = rows(sections)
        guard !rows.isEmpty else { return }
        let next = rows.firstIndex { $0.id == selection }.map { $0 + step } ?? (step > 0 ? 0 : rows.count - 1)
        selection = rows[min(max(next, 0), rows.count - 1)].id
    }

    func showHidden(_ shows: Bool, _ sections: [QuotaSection]) {
        showsHidden = shows
        if shows { folded.subtract(sections.filter { !$0.hidden.isEmpty }.map(\.id)) }
    }

    func setHidden(_ account: QuotaAccount, _ hidden: Bool, _ sections: [QuotaSection], _ store: QuotaStore) {
        guard account.pin != nil else { return }
        let rows = rows(sections)
        store.setHidden(account, hidden)
        if hidden, selection == account.id, let i = rows.firstIndex(of: account) {
            selection = (rows.dropFirst(i + 1).first ?? rows[..<i].last)?.id
        }
    }

    func hover(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }

    func refresh(_ store: QuotaStore) {
        refreshing = true
        Task {
            await store.refresh()
            refreshing = false
        }
    }
}

/// The limits of an account are in columns, or in a grid under its name when they do not fit.
enum QuotaLayout {
    /// `margin`: of the page. `leading` and `trailing`: of the rows in a card. `menu`: the slot at the end of a row.
    static let margin: CGFloat = 20, leading: CGFloat = 12, trailing: CGFloat = 8, menu: CGFloat = 20
    /// `gutter`: the mark of a row, or the chevron and the logo of a heading, up to the name.
    static let gutter = FilledMark.large + Space.sm
    static let name: CGFloat = 132, limit: CGFloat = 99, age: CGFloat = 64

    /// `scale`: the text size of the user, 1 at the default.
    static func hasColumns(_ count: Int, width: CGFloat, scale: CGFloat = 1) -> Bool {
        let fixed = 2 * margin + leading + gutter + menu + trailing
        return fixed + scale * (name + CGFloat(count) * limit + age) <= width
    }
}

/// What a limit shows: its value, and a grey line on its reset.
struct QuotaWords: Equatable {
    let value: String
    var line: String?

    init(_ limit: QuotaLimit, now: Date) {
        switch limit.value(now) {
        case nil:
            (value, line) = ("Not read", "since the reset")
            return
        case .percent(let left): value = Self.percent(left)
        case .text(let text, _): value = text
        case .unlimited: value = "Unlimited"
        }
        line = limit.resetsAt.map { (limit.level(now) == .empty ? "back " : "resets ") + Self.time($0, now: now) }
    }

    /// Rounded down, so it never says more than there is.
    static func percent(_ left: Double) -> String { left <= 0 ? "Empty" : left < 1 ? "<1% left" : "\(Int(left))% left" }

    private static func time(_ date: Date, now: Date) -> String {
        date.timeIntervalSince(now) < 24 * 3600 ? "at " + date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

extension QuotaState {
    var symbol: String {
        switch self {
        case .available: "checkmark"
        case .low: "battery.25percent"
        case .empty: "hourglass"
        case .signedOut: "person.fill.xmark"
        case .failed: "xmark"
        case .unread, .noValue: "questionmark"
        case .off: "minus"
        }
    }

    /// The colour role (DESIGN.md); nil: no fill.
    var base: NSColor? {
        switch self {
        case .available, .low: .systemGreen
        case .empty: .systemYellow
        case .signedOut: .systemOrange
        case .failed: .systemRed
        case .unread, .noValue: .systemGray
        case .off: nil
        }
    }

    /// The words of the mark, for VoiceOver.
    var name: String {
        switch self {
        case .available: "Has quota"
        case .low: "Low"
        case .empty: "Empty"
        case .signedOut: "Signed out"
        case .failed: "Read failed"
        case .unread: "Not read since the reset"
        case .noValue: "No value"
        case .off: "Off in magpie"
        }
    }

    /// The words under the name of the account, for a state that its limits do not show.
    var note: String? {
        switch self {
        case .signedOut, .failed, .noValue, .off: name
        case .available, .low, .empty, .unread: nil
        }
    }
}

extension QuotaStore.Problem {
    var title: String {
        switch self {
        case .noAnswer: "No Answer"
        case .blocked: "Request Blocked"
        case .keyRefused: "Key Refused"
        case .badReply: "Bad Reply"
        case .keychain: "Key Not Available"
        }
    }

    var words: (what: String, fix: String?) {
        switch self {
        case .noAnswer: ("magpie does not answer.", nil)
        case .blocked: ("macOS blocked the http request to magpie.", "Try again, or use an https address in Connection.")
        case .keyRefused: ("magpie refused the key.", "Set a new key in Connection.")
        case .badReply: ("magpie sent a reply that Rounds cannot read.", nil)
        case .keychain: ("Could not read the magpie key from Keychain.", "Try again, or set a new key in Connection.")
        }
    }
}

/// The AI Quota page (spec 5.4): a card for each service, a row for each account, a column for each limit.
struct QuotaView: View {
    let store: QuotaStore
    let state: QuotaPageState
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @FocusState private var listFocused: Bool
    @Environment(\.controlActiveState) private var windowState


    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The window title names the page for Mission Control; the page shows its own title.
            .navigationTitle(SettingsPage.quota.title)
            .toolbar(removing: .title)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let problem = store.problem, hasValues {
                    ErrorLine(text: [problem.words.what, "These are the last values.", problem.words.fix].compactMap { $0 }.joined(separator: " "))
                }
            }
            .toolbar {
                if store.address != nil {
                    if state.refreshing {
                        ToolbarItem(placement: .primaryAction) { ProgressView().controlSize(.small) }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Connection", systemImage: "gearshape") { state.openSheet(store.address) }
                            .disabled(store.isChanging)
                            .help("Change the connection to magpie")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh", systemImage: "arrow.clockwise") { state.refresh(store) }
                            .keyboardShortcut("r")
                            .disabled(store.isChanging || state.refreshing)
                            .help("Read the quota again (⌘R)")
                    }
                }
            }
            // Else the next Hide would leave its row in the list.
            .onChange(of: store.hidden.isEmpty, initial: true) { if $1 { state.showHidden(false, []) } }
            .onAppear { state.windowShows = true }
            .onReceive(Self.windowChanges) { _ in
                // Not `occlusionState`: the black windows of Dark Screens cover each window, also for a user on another Mac.
                let window = NSApp.windows.first { $0.identifier?.rawValue == SettingsState.windowID }
                state.windowShows = window?.isMiniaturized == false && !NSApp.isHidden
            }
            .task(id: state.windowShows) { if state.windowShows { await store.poll() } }
    }

    private static let windowChanges = Publishers.MergeMany([
        NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification,
    ].map { NotificationCenter.default.publisher(for: $0) })

    private var hasValues: Bool { store.reply?.accounts.isEmpty == false }

    @ViewBuilder private var content: some View {
        if store.address != nil, hasValues, let reply = store.reply {
            let hidden = store.hidden, sections = reply.sections(hidden: hidden)
            if hidden.count < reply.accounts.count || state.showsHidden {
                list(sections, hiddenCount: hidden.count)
            } else {
                VStack(spacing: 0) {
                    heading
                    allHidden(sections, count: hidden.count).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            VStack(spacing: 0) {
                heading
                noList.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var heading: some View { heading { EmptyView() } }

    /// `control`: at the end of the title, or under it in a narrow page.
    private func heading(@ViewBuilder _ control: () -> some View) -> some View {
        let layout = state.width < 480 ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: Space.sm))
        return layout {
            PageHeading(SettingsPage.quota.title, [SettingsPage.quota.summary, store.readAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))." }]
                .compactMap { $0 }.joined(separator: " "))
                .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.leading, QuotaLayout.margin + QuotaLayout.leading)
        .padding(.trailing, QuotaLayout.margin + QuotaLayout.trailing)
        .padding(.vertical, QuotaLayout.margin)
    }

    private static let hiddenSymbol = "rectangle.slash"

    private func allHidden(_ sections: [QuotaSection], count: Int) -> some View {
        ContentUnavailableView {
            Label(count == 1 ? "The Account Is Hidden" : "All \(count) Accounts Are Hidden", systemImage: Self.hiddenSymbol)
        } description: {
            Text("You hid \(count == 1 ? "it" : "them") on this page only. magpie did not change.")
        } actions: {
            Button("Show \(count) Hidden", systemImage: Self.hiddenSymbol) { state.showHidden(true, sections) }
        }
    }

    @ViewBuilder private var noList: some View {
        if store.address == nil {
            ContentUnavailableView {
                Label("Connect to magpie", systemImage: SettingsPage.quota.symbol)
            } description: {
                Text("This page shows the quota that magpie has for each AI account. Rounds needs the address of magpie and a read-only key.")
            } actions: {
                Button("Connect…") { state.openSheet(nil) }.buttonStyle(.borderedProminent)
            }
        } else if let problem = store.problem {
            ContentUnavailableView {
                Label(problem.title, systemImage: "exclamationmark.triangle")
            } description: {
                Text([problem.words.what, problem.words.fix].compactMap { $0 }.joined(separator: " "))
            } actions: {
                Button("Try Again") { state.refresh(store) }.disabled(store.isChanging || state.refreshing)
            }
        } else if store.reply == nil {
            ProgressView()
        } else {
            ContentUnavailableView("No Accounts", systemImage: SettingsPage.quota.symbol,
                                   description: Text("magpie answers, but it has no AI account. Add one in magpie."))
        }
    }

    private func list(_ sections: [QuotaSection], hiddenCount: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading {
                        if hiddenCount > 0 {
                            Toggle("Show \(hiddenCount) Hidden", systemImage: Self.hiddenSymbol,
                                   isOn: Binding(get: { state.showsHidden }, set: { state.showHidden($0, sections) }))
                                .toggleStyle(.button).fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: Space.sm) { ForEach(sections) { card($0, in: sections) } }
                        .padding(.horizontal, QuotaLayout.margin)
                        .padding(.bottom, QuotaLayout.margin)
                }
                // Without a minimum, the page cannot get narrower than its columns.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                // Not on the scroll view: its width includes a scroll bar that always shows.
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { state.width = $0 }
            }
            .onChange(of: state.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { state.move(1, sections); return .handled }
        .onKeyPress(.upArrow) { state.move(-1, sections); return .handled }
        // A key equivalent in the window comes before the menus. The menu of a row only names the key.
        .background {
            Button("Hide or Unhide") {
                // The values of now: a second press can come before the page draws the first one.
                let sections = store.reply?.sections(hidden: store.hidden) ?? []
                if let account = state.selected(sections) { toggleHidden(account, sections) }
            }
            // The character that the Delete key sends. Only a menu takes `.delete` (U+0008) for it.
            .keyboardShortcut("\u{7F}")
            .focusable(false)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private func toggleHidden(_ account: QuotaAccount, _ sections: [QuotaSection]) {
        state.setHidden(account, !store.hidden.contains(account.id), sections, store)
    }

    /// From the edge of a card to the edge of a hover fill in it.
    private static let fillInset = Space.xxs

    private func card(_ s: QuotaSection, in sections: [QuotaSection]) -> some View {
        let columns = QuotaLayout.hasColumns(s.columns.count, width: state.width, scale: scale)
        let rows = state.showsHidden ? s.accounts : s.shown, folded = state.folded.contains(s.id), hoverID = "section " + s.id
        let label = [s.title, s.shown.isEmpty ? nil : "\(s.shown.count)", s.hidden.isEmpty ? nil : "\(s.hidden.count) hidden"]
            .compactMap { $0 }.joined(separator: ", ")
        let service = service(s, columns: columns ? folded ? [] : s.columns : nil)
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if rows.isEmpty {
                    service.sectionLabel(Color.quiet)
                        .padding(.leading, Self.headingInset).padding(.vertical, Space.xxs)
                        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityAddTraits(.isHeader)
                } else {
                    FoldHeading(label: label, folded: folded, hovered: state.hovered == hoverID, inset: Self.headingInset, alignment: .center,
                                toggle: { state.folded.formSymmetricDifference([s.id]) }) { service }
                        .onHover { state.hover(hoverID, $0) }
                }
            }
            .padding(Self.fillInset)
            if !folded {
                ForEach(rows) { account in
                    Divider().padding(.leading, QuotaLayout.leading).padding(.trailing, QuotaLayout.trailing)
                    row(account, s, inColumns: columns, sections)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// From the hover fill of a heading to its logo.
    private static let headingInset = Space.lg

    /// `columns`: nil when the limits are under the names.
    private func service(_ s: QuotaSection, columns: [String]?) -> some View {
        HStack(spacing: 0) {
            logo(s.id).frame(width: QuotaLayout.gutter - (Self.headingInset + Self.fillInset - QuotaLayout.leading), alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(s.title).font(.body.weight(.semibold)).tracking(0).foregroundStyle(Color.primary)
                    if !s.shown.isEmpty { Text("\(s.shown.count)").monospacedDigit() }
                }
                if !s.hidden.isEmpty { Label("\(s.hidden.count) hidden", systemImage: Self.hiddenSymbol).labelIconToTitleSpacing(Space.xxs) }
            }
            .frame(width: columns == nil ? nil : scale * QuotaLayout.name, alignment: .leading)
            ForEach(columns ?? [], id: \.self) { cell(Text($0).tracking(0)) }
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder private func logo(_ service: String) -> some View {
        if ["claude", "codex"].contains(service) {
            Badge.origin(service, size: 18)
        } else {
            Image(systemName: "gauge.with.dots.needle.33percent").font(.body).frame(width: 18)
        }
    }

    /// A row: a click selects it. Selection is the accent fill; hover is the grey fill.
    private func row(_ account: QuotaAccount, _ s: QuotaSection, inColumns: Bool, _ sections: [QuotaSection]) -> some View {
        let selected = state.selection == account.id, hovered = state.hovered == account.id, active = windowState != .inactive
        let accented = selected && active, isHidden = s.hidden.contains(account.id)
        return Group {
            if isHidden {
                hiddenRow(account, sections)
            } else {
                shownRow(account, s.columns, inColumns: inColumns, selected: selected, sections)
            }
        }
        .padding(.leading, QuotaLayout.leading - Self.fillInset)
        .padding(.trailing, QuotaLayout.trailing - Self.fillInset)
        .foregroundStyle(accented ? .white : .primary)
        .environment(\.backgroundProminence, accented ? .increased : .standard)
        .background(accented ? AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor))
                    : selected ? AnyShapeStyle(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                    // No hover fill in a window that is not active: it would look like the grey selection.
                    : AnyShapeStyle(Color.primary.opacity(hovered && active ? Fill.hover : 0)),
                    in: .rect(cornerRadius: Radius.row))
        .contentShape(.rect)
        .onTapGesture {
            state.selection = account.id
            listFocused = true
        }
        .padding(.horizontal, Self.fillInset)
        .padding(.vertical, 2)
        .onHover { state.hover(account.id, $0) }
        .contextMenu { menu(account, isHidden, sections) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name), \(isHidden ? "Hidden" : account.state(store.now).name)")
        .accessibilityValue(isHidden ? "" : spoken(account))
        .accessibilityHint(account.pin == nil ? "You cannot hide it: " + Self.noPin : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions { if account.pin != nil { hideButton(account, isHidden, sections) } }
        .id(account.id)
    }

    private func spoken(_ account: QuotaAccount) -> String {
        ([account.plan] + account.limits.map { limit in
            let words = QuotaWords(limit, now: store.now)
            return [limit.name, words.value, words.line].compactMap { $0 }.joined(separator: " ")
        } + [age(account)]).compactMap { $0 }.joined(separator: ", ")
    }

    private func age(_ account: QuotaAccount) -> String? { account.readAt.map { RowAge.text($0, now: store.now) } }

    private static let noPin = "magpie gives this account no fixed ID."

    private func hideButton(_ account: QuotaAccount, _ isHidden: Bool, _ sections: [QuotaSection]) -> some View {
        Button(isHidden ? "Unhide Account" : "Hide Account", systemImage: Self.hiddenSymbol) { toggleHidden(account, sections) }
    }

    @ViewBuilder private func menu(_ account: QuotaAccount, _ isHidden: Bool, _ sections: [QuotaSection]) -> some View {
        hideButton(account, isHidden, sections).keyboardShortcut(.delete).disabled(account.pin == nil)
        if account.pin == nil { Text(Self.noPin) }
    }

    private func hiddenRow(_ account: QuotaAccount, _ sections: [QuotaSection]) -> some View {
        HStack(spacing: 0) {
            FilledMark(symbol: Self.hiddenSymbol, base: nil, size: FilledMark.large).frame(width: QuotaLayout.gutter, alignment: .leading)
            QuotaName(name: account.name, line: [account.plan, "Hidden"].compactMap { $0 }.joined(separator: " · "), isQuiet: true)
            Spacer(minLength: Space.xs)
            Button("Unhide") { toggleHidden(account, sections) }.controlSize(.small).fixedSize()
        }
        .padding(.vertical, 3)
    }

    private func shownRow(_ account: QuotaAccount, _ columns: [String], inColumns: Bool, selected: Bool, _ sections: [QuotaSection]) -> some View {
        let accountState = account.state(store.now)
        return HStack(alignment: .top, spacing: 0) {
            FilledMark(symbol: accountState.symbol, base: accountState.base, size: FilledMark.large)
                .frame(width: QuotaLayout.gutter, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: 0) {
                    QuotaName(name: account.name, line: [account.plan, accountState.note].compactMap { $0 }.joined(separator: " · "),
                              isQuiet: accountState == .off,
                              // A role colour is under 4.5:1 on the grey selection of a window that is not active.
                              base: !selected && [.signedOut, .failed].contains(accountState) ? accountState.base : nil)
                        .padding(.trailing, Space.xxs)
                        .frame(width: inColumns ? scale * QuotaLayout.name : nil, alignment: .leading)
                    if inColumns {
                        ForEach(columns, id: \.self) { name in
                            // The stack is there also with no limit: a frame around no view takes no width.
                            cell(ZStack { account.limits.first { $0.name == name }.map { QuotaLimitView(limit: $0, now: store.now) } })
                        }
                    }
                    Spacer(minLength: 0)
                    if let age = age(account) { Text(age).font(.caption2.monospaced()).modifier(QuietText()).fixedSize().padding(.top, 2) }
                }
                if !inColumns, !account.limits.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: scale * QuotaLayout.limit), spacing: 0, alignment: .topLeading)],
                              alignment: .leading, spacing: Space.xs) {
                        ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(limit.name).font(.subheadline.weight(.semibold)).modifier(QuietText())
                                QuotaLimitView(limit: limit, now: store.now)
                            }
                            .padding(.trailing, Space.xxs)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // Not removed: an open menu closes when its button goes, and the pointer leaves the row for the menu.
            Menu { menu(account, false, sections) } label: { Image(systemName: "ellipsis").frame(width: QuotaLayout.menu, height: 16).contentShape(.rect) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .focusable(false)
                .opacity(selected || state.hovered == account.id ? 1 : 0)
                .help("Hide this account")
        }
        .padding(.vertical, 7)
    }

    private func cell(_ content: some View) -> some View {
        content.padding(.trailing, Space.xxs).frame(width: scale * QuotaLayout.limit, alignment: .leading)
    }
}

/// The grey text of a row. On the accent fill of a selected row it is white at 85 %, as in My PRs.
private struct QuietText: ViewModifier {
    /// A role colour in place of grey.
    var base: NSColor?
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? Color.white.opacity(0.85) : base.map(Color.stateText) ?? .quiet)
    }
}

/// The name of an account, and the plan and a note under it.
private struct QuotaName: View {
    let name: String
    let line: String
    let isQuiet: Bool
    /// The role colour of `line`.
    var base: NSColor?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isQuiet { title.modifier(QuietText()) } else { title }
            if !line.isEmpty { Text(line).font(.callout).modifier(QuietText(base: base)) }
        }
    }

    private var title: Text { Text(name).fontWeight(.semibold) }
}

/// What is left of a limit, its bar and its reset.
private struct QuotaLimitView: View {
    let limit: QuotaLimit
    let now: Date

    var body: some View {
        let words = QuotaWords(limit, now: now), level = limit.level(now)
        // Such as usage credits.
        let isExtra = !limit.stopsAccount && limit.resetsAt == nil
        VStack(alignment: .leading, spacing: 1) {
            if level == nil || level == .empty {
                value(words, level == .empty && isExtra ? nil : level == .empty ? .empty : .unread)
                    .modifier(QuietText(base: level == .empty && !isExtra ? .systemYellow : nil))
            } else {
                value(words, level == .low ? .low : nil)
            }
            if case .percent(let left) = limit.value(now), left > 0, !isExtra {
                QuotaBar(left: left)
            }
            if let line = words.line { Text(line).font(.caption).modifier(QuietText()) }
        }
    }

    /// `state`: whose glyph is before the words, as on the tile of an account.
    private func value(_ words: QuotaWords, _ state: QuotaState?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xxs) {
            if let state { Image(systemName: state.symbol).font(.caption) }
            Text(words.value).fontWeight([.low, .empty].contains(state) ? .semibold : .regular).monospacedDigit()
        }
    }
}

/// How much is left, as a length. Not the bar of the system: that one is grey while the window is not active.
private struct QuotaBar: View {
    let left: Double
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        (prominence == .increased ? .white : Color.tile(.systemGreen)).frame(width: 84 * left / 100)
            .frame(width: 84, height: 6, alignment: .leading)
            .background(prominence == .increased ? Color.white.opacity(0.3) : .primary.opacity(Fill.hover))
            .clipShape(.capsule)
            .padding(.vertical, 2)
    }
}

/// Asks for the address and the key of magpie (spec 5.4).
struct QuotaConnectionSheet: View {
    let store: QuotaStore
    @Bindable var state: QuotaPageState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to magpie").font(.headline)
            Text("Make a read-only gateway key in magpie. It can read the quota, but it cannot use a model. The key stays in your Keychain.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Address")
                    // Verbatim, or the example draws as a link.
                    TextField("Address", text: $state.address, prompt: Text(verbatim: "https://magpie.example")).labelsHidden().accessibilityLabel("Address")
                }
                GridRow {
                    Text("Key")
                    SecureField("Key", text: $state.key, prompt: Text("Paste the read-only key")).labelsHidden().accessibilityLabel("Key")
                }
            }
            .textFieldStyle(.roundedBorder)
            if let error = state.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if store.address != nil {
                    Button("Disconnect") { run { await store.disconnect() } }
                }
                Spacer()
                Button("Cancel") { state.closeSheet() }
                Button("Connect") {
                    run { [address = state.address, key = state.key] in await store.connect(address: address, key: key) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled([state.address, state.key].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
        }
        .disabled(store.isChanging)
        .interactiveDismissDisabled(store.isChanging)
        .padding(20)
        .frame(width: 460)
    }

    private func run(_ change: @escaping () async -> String?) {
        Task {
            state.error = await change()
            if state.error == nil { state.closeSheet() }
            // Also after a failure: the change dropped the read that ran.
            await store.refresh()
        }
    }
}
