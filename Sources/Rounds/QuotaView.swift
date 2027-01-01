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
    /// A row, or the heading of a service (`headingID`).
    var selection: String?
    private(set) var showsHidden = false
    /// Not known before the first layout.
    var width = CGFloat.infinity
    /// False while the window is minimized or the app is hidden.
    var windowShows = true
    var sheet = false
    var address = ""
    /// Cleared at any close, as `refreshKey`: the saved keys are only in the Keychain.
    var key = ""
    var refreshKey = ""
    var error: String?
    @ObservationIgnored private var change: Task<Void, Never>?
    /// Tests replace it.
    @ObservationIgnored var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    func openSheet(_ address: MagpieAddress?) {
        closeSheet()
        (self.address, sheet) = (address?.url.absoluteString ?? "", true)
    }

    /// A save that started goes on.
    func closeSheet() {
        change?.cancel()
        (change, key, refreshKey, error, sheet) = (nil, "", "", nil, false)
    }

    func connect(_ store: QuotaStore) {
        run(store) { [address, key, refreshKey] in await store.connect(address: address, key: key, refreshKey: refreshKey) }
    }

    func disconnect(_ store: QuotaStore) { run(store) { await store.disconnect() } }

    private func run(_ store: QuotaStore, _ work: @escaping () async -> String?) {
        change = Task {
            let error = await work()
            if !Task.isCancelled {
                self.error = error
                if error == nil { closeSheet() }
            }
            // Also after a failure: the change dropped the read that ran.
            await store.read()
        }
    }

    static func headingID(_ service: String) -> String { "section " + service }

    func rows(_ sections: [QuotaSection]) -> [QuotaAccount] {
        sections.flatMap { folded.contains($0.id) ? [] : showsHidden ? $0.accounts : $0.shown }
    }

    func selected(_ sections: [QuotaSection]) -> QuotaAccount? { rows(sections).first { $0.id == selection } }

    func target(_ sections: [QuotaSection]) -> RefreshTarget? {
        selected(sections).map(RefreshTarget.account) ?? sections.first { Self.headingID($0.id) == selection }.map { .service($0.id) }
    }

    func move(_ step: Int, _ sections: [QuotaSection]) {
        let ids = sections.flatMap { [Self.headingID($0.id)] + rows([$0]).map(\.id) }
        guard !ids.isEmpty else { return }
        let next = ids.firstIndex { $0 == selection }.map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1)
        selection = ids[min(max(next, 0), ids.count - 1)]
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
}

/// The limits of an account are in columns, or in a grid under its name when they do not fit.
enum QuotaLayout {
    /// `margin`: of the page. `menu`: the slot at the end of a row.
    static let margin: CGFloat = 20, menu: CGFloat = 20
    static let name: CGFloat = 132, limit: CGFloat = 99, age: CGFloat = 64
    /// The height of a name with one line under it.
    static let nameWithLine: CGFloat = 31

    /// The page width that a service with `count` limits needs for its columns. `scale`: the text size of the user, 1 at the default.
    private static func width(_ count: Int, _ scale: CGFloat) -> CGFloat {
        2 * margin + CardLayout.leading + CardLayout.gutter + menu + CardLayout.trailing + scale * (name + CGFloat(count) * limit + age)
    }

    static func hasColumns(_ count: Int, width: CGFloat, scale: CGFloat = 1) -> Bool { self.width(count, scale) <= width }

    /// As wide as a settings page, so the ages stay near the limits, and wider only for columns. `widest`: the most limits of a service.
    static func maxWidth(widest: Int, scale: CGFloat = 1) -> CGFloat { max(PageLayout.form, width(widest, scale)) }
}

/// What a limit shows: its value, and a grey line on its reset.
struct QuotaWords: Equatable {
    let value: String
    var line: String?

    /// `style`: the locale, the calendar and the time zone of the reset.
    init(_ limit: QuotaLimit, now: Date, style: Date.FormatStyle = .init()) {
        switch limit.value(now) {
        case nil:
            (value, line) = ("Not read", "since the reset")
            return
        case .percent(let left): value = Self.percent(left)
        case .text(let text, _): value = text
        case .unlimited: value = "Unlimited"
        }
        line = limit.resetsAt.map { (limit.level(now) == .empty ? "back " : "resets ") + Self.time($0, now: now, style) }
    }

    /// Rounded down, so it never says more than there is.
    static func percent(_ left: Double) -> String { left <= 0 ? "Empty" : left < 1 ? "<1% left" : "\(Int(left))% left" }

    /// The weekday, not "tomorrow": that is too wide for a column.
    private static func time(_ date: Date, now: Date, _ style: Date.FormatStyle) -> String {
        if style.calendar.isDate(date, inSameDayAs: now) { return "at " + date.formatted(style.hour().minute()) }
        let day = style.weekday(.abbreviated)
        return date.formatted(date.timeIntervalSince(now) < 24 * 3600 ? day.hour().minute() : day.day().month(.abbreviated))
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
        case .noAnswer, .timeout: "No Answer"
        case .blocked: "Request Blocked"
        case .keyRefused, .refreshKeyRefused, .refreshKeyLimited: "Key Refused"
        case .badReply: "Bad Reply"
        case .keychain: "Key Not Available"
        }
    }

    var words: (what: String, fix: String?) {
        switch self {
        case .noAnswer: ("magpie does not answer.", nil)
        case .timeout: ("magpie did not answer in time.", nil)
        case .blocked: ("macOS blocked the http request to magpie.", "Try again, or use an https address in Connection.")
        case .keyRefused: ("magpie refused the key.", "Set a new key in Connection.")
        case .refreshKeyRefused: ("magpie refused the refresh key.", "Set a new one in Connection.")
        case .refreshKeyLimited: ("The refresh key cannot refresh. It needs full access, and quotas on if it has a limit.", nil)
        case .badReply: ("magpie sent a reply that Rounds cannot read.", nil)
        case .keychain: ("Could not read the magpie key from Keychain.", "Try again, or set a new key in Connection.")
        }
    }

    var sentence: String { [words.what, words.fix].compactMap { $0 }.joined(separator: " ") }
}

extension RefreshOff {
    var words: String {
        switch self {
        case .noKey: "Add a refresh key in Connection."
        case .cannotName: "magpie cannot tell it from the others. Refresh the service."
        }
    }
}

extension QuotaResult {
    var mark: String {
        switch self {
        case .updated: "Updated"
        case .justUpdated: "Just updated"
        case .notAsked: "Not asked"
        case .notUpdated: "Not updated"
        }
    }
}

extension QuotaOutcome {
    /// `service`: the title of the service that the user refreshed. `isFull`: with the name of each account.
    func line(service: String?, isFull: Bool = false, isHidden: (QuotaAccount) -> Bool) -> String {
        let updated = results.contains { $0.result == .updated }
        var parts = failures
        if updated { parts.append("Updated \(time.formatted(date: .omitted, time: .shortened)).") }
        if failures.isEmpty, !results.isEmpty, results.allSatisfy({ $0.result == .justUpdated }) {
            parts.append("Just updated. magpie reads again \(isPlain ? "one minute after the last read" : "30 seconds after the last refresh").")
        }
        let noneUpdated = results.count > 1 && results.allSatisfy { $0.result == .notUpdated }
        if noneUpdated { parts.append("No account updated.") }
        for result in noneUpdated ? [] : [QuotaResult.notUpdated, .notAsked] {
            let accounts = results.filter { $0.result == result }.map(\.account)
            if accounts.isEmpty { continue }
            if case .account = target { parts.append(result.mark + "."); continue }
            let names = accounts.filter { !isHidden($0) }.map(\.name), most = isFull ? names.count : 3, more = names.count - most
            parts.append(result.mark + ": " + [
                names.isEmpty ? nil : names.prefix(most).joined(separator: ", ") + (more > 0 ? " and \(more) more" : ""),
                names.count == accounts.count ? nil : "\(accounts.count - names.count) hidden",
            ].compactMap { $0 }.joined(separator: ", ") + ".")
        }
        let name: String? = switch target {
        case .all: nil
        case .service: service
        case .account(let account): isHidden(account) ? "Hidden account" : account.name
        }
        return (name.map { $0 + ": " } ?? "") + parts.joined(separator: " ")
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
                    ToolbarItem(placement: .primaryAction) {
                        Button("Connection", systemImage: "gearshape") { state.openSheet(store.address) }
                            .disabled(store.isChanging)
                            .help("Change the connection to magpie")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { refresh(.all) } label: {
                            Label("Refresh", systemImage: Self.refreshSymbol).opacity(store.refreshing == .all ? 0 : 1)
                                .overlay { if store.refreshing == .all { ProgressView().controlSize(.small) } }
                        }
                        .keyboardShortcut("r")
                        .disabled(!store.canRefresh(.all))
                        .help(store.refreshOff(.all)?.words ?? "Refresh all accounts (⌘R)")
                    }
                }
            }
            .onChange(of: store.hidden.isEmpty, initial: true) { if $1 { state.showHidden(false, []) } }
            .onAppear { state.windowShows = true }
            .onReceive(Self.windowChanges) { _ in
                // Not `occlusionState`: the black windows of Dark Screens cover each window, also for a user on another Mac.
                let window = NSApp.windows.first { $0.identifier?.rawValue == SettingsState.windowID }
                state.windowShows = window?.isMiniaturized == false && !NSApp.isHidden
            }
            .task(id: state.windowShows) { if state.windowShows { await store.poll() } }
            // Not the outcome: a later read can make it shorter.
            .onChange(of: store.outcome?.time) { if let line = outcomeLine(isFull: true) { AccessibilityNotification.Announcement(line).post() } }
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
                    heading.modifier(PageWidth(limit: PageLayout.form))
                    allHidden(sections, count: hidden.count).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            VStack(spacing: 0) {
                heading.modifier(PageWidth(limit: PageLayout.form))
                noList.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private static let refreshSymbol = "arrow.clockwise"

    /// Only for an action of the user.
    private func refresh(_ target: RefreshTarget?) {
        if let event = state.currentEvent(), event.type == .keyDown, event.isARepeat { return }
        if let target { store.refresh(target) }
    }

    private func outcomeLine(isFull: Bool) -> String? {
        guard let outcome = store.outcome else { return nil }
        var service: String?
        if case .service(let id) = outcome.target { service = store.reply?.accounts.first { $0.service == id }?.serviceTitle ?? id }
        return outcome.line(service: service, isFull: isFull, isHidden: store.isHidden)
    }

    private func summary(isFull: Bool) -> String {
        if store.refreshing == .all { return "Reading all accounts. This can take a minute." }
        if let line = outcomeLine(isFull: isFull) { return line }
        let isOff = hasValues && store.refreshOff(.all) == .noKey
        return [isOff ? nil : SettingsPage.quota.summary, store.readAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))." },
                isOff ? "Refresh is off: add a refresh key in Connection." : nil].compactMap { $0 }.joined(separator: " ")
    }

    private var heading: some View { heading { EmptyView() } }

    private func heading(@ViewBuilder _ control: () -> some View) -> some View {
        let isNarrow = state.width < 480, title = SettingsPage.quota.title
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: Space.sm))
        return layout {
            // Always the same room, so a long result moves nothing. In a wide page its second line goes into the margin over the list.
            PageHeading(title, isNarrow ? " \n " : " ").hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) { PageHeading(title, summary(isFull: false), full: summary(isFull: true)).lineLimit(2) }
            control()
        }
        .padding(.leading, QuotaLayout.margin + CardLayout.leading)
        .padding(.trailing, QuotaLayout.margin + CardLayout.trailing)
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
                Label {
                    Text(problem.title)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            } description: {
                Text(problem.sentence)
            } actions: {
                Button("Try Again") { Task { await store.read() } }.disabled(store.isChanging)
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
                    VStack(alignment: .leading, spacing: Space.sm) { ForEach(sections) { card($0) } }
                        .padding(.horizontal, QuotaLayout.margin)
                        .padding(.bottom, QuotaLayout.margin)
                }
                .modifier(PageWidth(limit: QuotaLayout.maxWidth(widest: sections.map(\.columns.count).max() ?? 0, scale: scale)) { state.width = $0 })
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
            Group {
                Button("Hide or Unhide") {
                    if let account = state.selected(sectionsNow) { toggleHidden(account) }
                }
                // The character that the Delete key sends. Only a menu takes `.delete` (U+0008) for it.
                .keyboardShortcut("\u{7F}")
                Button("Refresh the Selection") { refresh(state.target(sectionsNow)) }.keyboardShortcut("r", modifiers: [.command, .option])
            }
            .focusable(false)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    /// Not the sections that the page drew: a second key press can come before the next draw.
    private var sectionsNow: [QuotaSection] { store.reply?.sections(hidden: store.hidden) ?? [] }

    private func toggleHidden(_ account: QuotaAccount) {
        state.setHidden(account, !store.hidden.contains(account.id), sectionsNow, store)
    }

    private func card(_ s: QuotaSection) -> some View {
        let columns = QuotaLayout.hasColumns(s.columns.count, width: state.width, scale: scale)
        let rows = state.showsHidden ? s.accounts : s.shown, folded = state.folded.contains(s.id), headingID = QuotaPageState.headingID(s.id)
        let label = [s.title, s.shown.isEmpty ? nil : "\(s.shown.count)", s.hidden.isEmpty ? nil : "\(s.hidden.count) hidden"]
            .compactMap { $0 }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 0) {
            CardHeading(s.title, count: s.shown.isEmpty ? nil : s.shown.count, label: label, titleWidth: columns ? scale * QuotaLayout.name : nil,
                        folded: rows.isEmpty ? nil : folded, hovered: state.hovered == headingID,
                        selected: state.selection == headingID, onHover: { state.hover(headingID, $0) },
                        toggle: { state.folded.formSymmetricDifference([s.id]) }) {
                logo(s.id)
            } note: {
                if !s.hidden.isEmpty { Label("\(s.hidden.count) hidden", systemImage: Self.hiddenSymbol).labelIconToTitleSpacing(Space.xxs) }
            } columns: {
                if columns, !folded { ForEach(s.columns, id: \.self) { cell(Text($0).tracking(0)) } }
            } control: {
                refreshButton(s)
            }
            .id(headingID)
            if !folded {
                ForEach(rows) { account in
                    Divider().padding(.leading, CardLayout.leading).padding(.trailing, CardLayout.trailing)
                    row(account, s, inColumns: columns)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func refreshButton(_ s: QuotaSection) -> some View {
        let target = RefreshTarget.service(s.id), off = store.refreshOff(target)
        return Button { refresh(target) } label: {
            // Not on the button: a button with no opacity is not there for VoiceOver.
            Image(systemName: Self.refreshSymbol).modifier(QuietText()).opacity(store.refreshing == target ? 0 : 1)
                .frame(width: QuotaLayout.menu, height: 16).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!store.canRefresh(target))
        .help(off?.words ?? "Refresh \(s.title)")
        .accessibilityLabel("Refresh \(s.title)")
        .accessibilityHint(off?.words ?? "")
        // Takes no room, so nothing moves.
        .overlay(alignment: .trailing) { if store.refreshing == target { QuotaReading(isTrailing: true) } }
    }

    @ViewBuilder private func logo(_ service: String) -> some View {
        if ["claude", "codex"].contains(service) {
            Badge.origin(service, size: 18)
        } else {
            Image(systemName: "gauge.with.dots.needle.33percent").font(.body).frame(width: 18)
        }
    }

    private func row(_ account: QuotaAccount, _ s: QuotaSection, inColumns: Bool) -> some View {
        let selected = state.selection == account.id, hovered = state.hovered == account.id
        let isHidden = s.hidden.contains(account.id), off = store.refreshOff(.account(account))
        return Group {
            if isHidden {
                hiddenRow(account)
            } else {
                shownRow(account, s.columns, inColumns: inColumns, selected: selected)
            }
        }
        .padding(.leading, CardLayout.leading - CardLayout.fillInset)
        .padding(.trailing, CardLayout.trailing - CardLayout.fillInset)
        .rowFill(selected: selected, hovered: hovered, active: windowState != .inactive)
        .contentShape(.rect)
        .onTapGesture {
            state.selection = account.id
            listFocused = true
        }
        .padding(.horizontal, CardLayout.fillInset)
        .padding(.vertical, 2)
        .onHover { state.hover(account.id, $0) }
        .contextMenu { menu(account, isHidden) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name), \(isHidden ? "Hidden" : account.state(store.now).name)")
        .accessibilityValue(isHidden ? note(account) ?? "" : spoken(account))
        .accessibilityHint([off.map { "You cannot refresh it: " + $0.words }, account.pin == nil ? "You cannot hide it: " + Self.noPin : nil]
            .compactMap { $0 }.joined(separator: " "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            if store.canRefresh(.account(account)) { refreshButton(account) }
            if account.pin != nil { hideButton(account, isHidden) }
        }
        .id(account.id)
    }

    private func spoken(_ account: QuotaAccount) -> String {
        ([account.plan] + account.limits.map { limit in
            let words = QuotaWords(limit, now: store.now)
            return [limit.name, words.value, words.line].compactMap { $0 }.joined(separator: " ")
        } + [age(account), note(account)]).compactMap { $0 }.joined(separator: ", ")
    }

    private func age(_ account: QuotaAccount) -> String? { account.readAt.map { RowAge.text($0, now: store.now) } }

    private func isReading(_ account: QuotaAccount) -> Bool {
        if case .account(let read) = store.refreshing { read.isSame(as: account) } else { false }
    }

    private func note(_ account: QuotaAccount) -> String? { isReading(account) ? "Reading" : store.outcome?.mark(account)?.mark }

    private static let noPin = "magpie gives this account no fixed ID."

    private func refreshButton(_ account: QuotaAccount) -> some View {
        Button("Refresh Account", systemImage: Self.refreshSymbol) { refresh(.account(account)) }
    }

    private func hideButton(_ account: QuotaAccount, _ isHidden: Bool) -> some View {
        Button(isHidden ? "Unhide Account" : "Hide Account", systemImage: Self.hiddenSymbol) { toggleHidden(account) }
    }

    @ViewBuilder private func menu(_ account: QuotaAccount, _ isHidden: Bool) -> some View {
        refreshButton(account).keyboardShortcut("r", modifiers: [.command, .option]).disabled(!store.canRefresh(.account(account)))
        if let off = store.refreshOff(.account(account)) { Text(off.words) }
        hideButton(account, isHidden).keyboardShortcut(.delete).disabled(account.pin == nil)
        if account.pin == nil { Text(Self.noPin) }
    }

    private func hiddenRow(_ account: QuotaAccount) -> some View {
        HStack(spacing: 0) {
            FilledMark(symbol: Self.hiddenSymbol, base: nil, size: FilledMark.large).frame(width: CardLayout.gutter, alignment: .leading)
            QuotaName(name: account.name, line: [account.plan, "Hidden"].compactMap { $0 }.joined(separator: " · "), isQuiet: true)
            // Always room for the note, so nothing moves.
            Spacer(minLength: scale * QuotaLayout.age + Space.xs).overlay(alignment: .trailing) {
                Group { if isReading(account) { QuotaReading() } else if let note = note(account) { QuotaMark(text: note) } }.padding(.trailing, Space.xs)
            }
            Button("Unhide") { toggleHidden(account) }.controlSize(.small).fixedSize()
        }
        .padding(.vertical, 3)
    }

    private func shownRow(_ account: QuotaAccount, _ columns: [String], inColumns: Bool, selected: Bool) -> some View {
        let accountState = account.state(store.now)
        return HStack(alignment: .top, spacing: 0) {
            FilledMark(symbol: accountState.symbol, base: accountState.base, size: FilledMark.large)
                .frame(width: CardLayout.gutter, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: 0) {
                    QuotaName(name: account.name, line: [account.plan, accountState.note].compactMap { $0 }.joined(separator: " · "),
                              isQuiet: accountState == .off,
                              // A role colour is under 4.5:1 on the grey selection of a window that is not active.
                              base: !selected && [.signedOut, .failed].contains(accountState) ? accountState.base : nil)
                        .frame(width: inColumns ? scale * QuotaLayout.name : nil, alignment: .leading)
                    if inColumns {
                        ForEach(columns, id: \.self) { name in
                            // The stack is there also with no limit: a frame around no view takes no width.
                            cell(ZStack { account.limits.first { $0.name == name }.map { QuotaLimitView(limit: $0, now: store.now) } })
                        }
                    }
                    Spacer(minLength: 0)
                    ageView(account)
                }
                // Without columns, a name with no line under it leaves no room for the note under the age.
                .frame(minHeight: inColumns ? nil : scale * QuotaLayout.nameWithLine, alignment: .top)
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
            Menu { menu(account, false) } label: { Image(systemName: "ellipsis").frame(width: QuotaLayout.menu, height: 16).contentShape(.rect) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .focusable(false)
                .opacity(selected || state.hovered == account.id ? 1 : 0)
                .help("Refresh or hide this account")
        }
        .padding(.vertical, 7)
    }

    /// Overlays, so the row and its values do not move.
    private func ageView(_ account: QuotaAccount) -> some View {
        let isReading = isReading(account)
        return Text(age(account) ?? " ").font(.caption2.monospaced()).modifier(QuietText()).fixedSize()
            .opacity(isReading ? 0 : 1)
            .overlay(alignment: .trailing) { if isReading { QuotaReading() } }
            .overlay(alignment: .topTrailing) { if !isReading, let note = note(account) { QuotaMark(text: note).offset(y: scale * 13) } }
            .padding(.top, 2)
    }

    private func cell(_ content: some View) -> some View {
        content.padding(.trailing, Space.xxs).frame(width: scale * QuotaLayout.limit, alignment: .leading)
    }
}

/// The content of the page, at the left of a wide window. The scroll view keeps the full width.
private struct PageWidth: ViewModifier {
    let limit: CGFloat
    var changed: (CGFloat) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            // Without a minimum, the page cannot get narrower than its columns.
            .frame(minWidth: 0, maxWidth: limit, alignment: .leading)
            // Not on the scroll view: its width includes a scroll bar that always shows.
            .onGeometryChange(for: CGFloat.self, of: \.size.width, action: changed)
            .frame(maxWidth: .infinity, alignment: .leading)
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

struct QuotaReading: View {
    /// If true, the spinner takes the place of the Refresh button.
    var isTrailing = false
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        HStack(spacing: Space.xxs) {
            if !isTrailing { spinner }
            Text("Reading").font(.caption2.monospaced()).tracking(0).modifier(QuietText())
            if isTrailing { spinner.frame(width: QuotaLayout.menu) }
        }
        .fixedSize()
    }

    /// The spinner of the system takes no colour, and it almost disappears on the accent fill of a selected row.
    private var spinner: some View {
        ProgressView().controlSize(.mini).opacity(prominence == .increased ? 0 : 1).overlay {
            if prominence == .increased {
                Image(systemName: "progress.indicator").font(.caption.weight(.semibold)).symbolEffect(.variableColor.iterative).modifier(QuietText())
            }
        }
    }
}

private struct QuotaMark: View {
    let text: String
    var body: some View { Text(text).font(.caption.weight(.semibold)).fixedSize() }
}

/// The name of an account, and the plan and a note under it.
struct QuotaName: View {
    let name: String
    let line: String
    let isQuiet: Bool
    /// The role colour of `line`.
    var base: NSColor?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group { if isQuiet { title.modifier(QuietText()) } else { title } }.lineLimit(1).truncationMode(.middle).help(name)
            if !line.isEmpty { Text(line).font(.callout).modifier(QuietText(base: base)) }
        }
        .padding(.trailing, Space.sm)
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

/// Asks for the address and the keys of magpie (spec 5.4).
struct QuotaConnectionSheet: View {
    let store: QuotaStore
    @Bindable var state: QuotaPageState

    private static let commands = """
        magpie gateway-key add Rounds --read-only
        magpie gateway-key add "Rounds Refresh" --read-only
        magpie gateway-key list
        magpie gateway-key limit <id> total --cost 1
        magpie gateway-key quotas <id> on
        magpie gateway-key access <id> full
        """

    var body: some View {
        let typed = (try? MagpieAddress(state.address))?.server, saved = store.address?.server
        let isSame = typed != nil && typed == saved, hasRefreshKey = isSame && store.refreshKey == .set
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to magpie").font(.headline)
            Text("Rounds reads the quota with the read-only key. It uses the refresh key only to refresh, and to test it when you connect. Both keys stay in your Keychain.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Address")
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        // Verbatim, or the example draws as a link.
                        TextField("Address", text: $state.address, prompt: Text(verbatim: "https://magpie.example")).labelsHidden().accessibilityLabel("Address")
                        if typed != nil, saved != nil, !isSame { note("The saved keys are for the old address. Paste the keys for this one.") }
                    }
                }
                keyRow("Read-only key", $state.key, isSaved: isSame, paste: "Paste the read-only key")
                keyRow("Refresh key", $state.refreshKey, isSaved: hasRefreshKey, paste: "Paste a refresh key", note: "Optional. Without it, Refresh is off.")
            }
            .textFieldStyle(.roundedBorder)
            .disabled(store.isChanging)
            DisclosureGroup("How to make the keys") {
                VStack(alignment: .leading, spacing: Space.xs) {
                    note("The first key can only read. Refresh needs a key with full access, which could also use AI models. Rounds never does that, but give the key a small spending limit first. A key with a limit sees the accounts only with quotas on.")
                    Text(verbatim: Self.commands).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    note("\"add\" prints each key one time. For <id>, use the ID that \"list\" shows for Rounds Refresh.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.xxs)
            }
            if let error = state.error { NoteLine(error, .failed) }
            HStack {
                if saved != nil {
                    Button("Disconnect") { state.disconnect(store) }.disabled(store.isChanging)
                }
                Spacer()
                if store.change == .testing { ProgressView().controlSize(.small).accessibilityLabel("Testing the keys") }
                Button("Cancel") { state.closeSheet() }.disabled(store.change == .saving)
                Button("Connect") { state.connect(store) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.isChanging || isBlank(state.address) || isBlank(state.key) && (!isSame || isBlank(state.refreshKey)))
            }
        }
        .interactiveDismissDisabled(store.change == .saving)
        .padding(20)
        .frame(width: 480)
    }

    private func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func keyRow(_ title: String, _ key: Binding<String>, isSaved: Bool, paste: String, note text: String? = nil) -> some View {
        GridRow {
            Text(title)
            VStack(alignment: .leading, spacing: Space.xxs) {
                SecureField(title, text: key, prompt: Text(isSaved ? "Saved. Paste a new key to replace it" : paste)).labelsHidden().accessibilityLabel(title)
                if let text { note(text) }
            }
        }
    }
}
