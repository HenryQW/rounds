import Combine
import Observation
import RoundsCore
import RoundsUI
import SwiftUI

/// The folds and the hover of the AI Quota page, and its connection sheet. The window keeps it while the page is closed.
@MainActor @Observable
final class QuotaPageState {
    /// The services whose section is folded.
    var folded: Set<String> = []
    var hovered: String?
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
    static let name: CGFloat = 134, limit: CGFloat = 104, age: CGFloat = 64

    /// `scale`: the text size of the user, 1 at the default.
    static func hasColumns(_ count: Int, width: CGFloat, scale: CGFloat = 1) -> Bool {
        let gaps = 2 * Space.xs + Space.xl + FilledMark.size + Space.sm + Space.md
        return gaps + scale * (name + CGFloat(count) * limit + age) <= width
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

/// The AI Quota page (spec 5.4): a section for each service, a row for each account, a column for each limit.
struct QuotaView: View {
    let store: QuotaStore
    let state: QuotaPageState
    @ScaledMetric(relativeTo: .callout) private var scale: CGFloat = 1

    private var narrow: Bool { state.width < 480 }
    private var inset: CGFloat { narrow ? Space.lg : Space.xl }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(SettingsPage.quota.title)
            .navigationSubtitle(store.readAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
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
        if store.address == nil {
            ContentUnavailableView {
                Label("Connect to magpie", systemImage: SettingsPage.quota.symbol)
            } description: {
                Text("This page shows the quota that magpie has for each AI account. Rounds needs the address of magpie and a read-only key.")
            } actions: {
                Button("Connect…") { state.openSheet(nil) }.buttonStyle(.borderedProminent)
            }
        } else if hasValues, let reply = store.reply {
            list(reply.sections)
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

    private func list(_ sections: [QuotaSection]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section($0, isFirst: $0.id == sections.first?.id) }
            }
            // Without a minimum, the page cannot get narrower than its columns.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.xs)
            .padding(.bottom, Space.xs)
            // Not on the scroll view: its width includes a scroll bar that always shows.
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { state.width = $0 }
        }
    }

    @ViewBuilder private func section(_ s: QuotaSection, isFirst: Bool) -> some View {
        let columns = QuotaLayout.hasColumns(s.columns.count, width: state.width, scale: scale)
        let folded = state.folded.contains(s.id)
        FoldHeading(label: "\(s.title), \(s.accounts.count)", folded: folded, hovered: state.hovered == s.id, inset: inset,
                    toggle: { state.folded.formSymmetricDifference([s.id]) }) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(s.title)
                Text("\(s.accounts.count)").monospacedDigit()
            }
            .frame(width: columns ? FilledMark.size + Space.sm + scale * QuotaLayout.name : nil, alignment: .leading)
            if columns, !folded {
                ForEach(s.columns, id: \.self) { cell(Text($0)) }
            }
        }
        .onHover { if $0 { state.hovered = s.id } else if state.hovered == s.id { state.hovered = nil } }
        .padding(.top, isFirst ? Space.xs : Space.sm)
        if !folded {
            ForEach(s.accounts) { row($0, s.columns, inColumns: columns) }
        }
    }

    private func row(_ account: QuotaAccount, _ columns: [String], inColumns: Bool) -> some View {
        let accountState = account.state(store.now)
        let age = account.readAt.map { RowAge.text($0, now: store.now) }
        return HStack(alignment: .top, spacing: Space.sm) {
            FilledMark(symbol: accountState.symbol, base: accountState.base)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: 0) {
                    who(account, accountState)
                        .padding(.trailing, Space.xs)
                        .frame(width: inColumns ? scale * QuotaLayout.name : nil, alignment: .leading)
                    if inColumns {
                        ForEach(columns, id: \.self) { name in
                            // The stack is there also with no limit: a frame around no view takes no width.
                            cell(ZStack { account.limits.first { $0.name == name }.map { value($0) } })
                        }
                    }
                    Spacer(minLength: 0)
                    if let age { Text(age).font(.caption2.monospaced()).foregroundStyle(Color.quiet).fixedSize() }
                }
                if !inColumns, !account.limits.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: scale * QuotaLayout.limit), spacing: 0, alignment: .topLeading)],
                              alignment: .leading, spacing: Space.xs) {
                        ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(limit.name).font(.caption).foregroundStyle(Color.quiet)
                                value(limit)
                            }
                            .padding(.trailing, Space.xxs)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, inset)
        .padding(.trailing, Space.md)
        .padding(.vertical, inColumns ? 5 : Space.xs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.name), \(accountState.name)")
        .accessibilityValue(([account.plan] + account.limits.map { limit in
            let words = QuotaWords(limit, now: store.now)
            return [limit.name, words.value, words.line].compactMap { $0 }.joined(separator: " ")
        } + [age]).compactMap { $0 }.joined(separator: ", "))
    }

    private func who(_ account: QuotaAccount, _ accountState: QuotaState) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(account.name).font(.callout.weight(.medium)).foregroundStyle(accountState == .off ? Color.quiet : .primary)
            let line = [account.plan, accountState.note].compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line).font(.caption)
                    .foregroundStyle([.signedOut, .failed].contains(accountState) ? accountState.base.map(Color.stateText) ?? .quiet : .quiet)
            }
        }
    }

    private func cell(_ content: some View) -> some View {
        content.padding(.trailing, Space.xxs).frame(width: scale * QuotaLayout.limit, alignment: .leading)
    }

    @ViewBuilder private func value(_ limit: QuotaLimit) -> some View {
        let words = QuotaWords(limit, now: store.now), level = limit.level(store.now)
        // Such as usage credits.
        let isExtra = !limit.stopsAccount && limit.resetsAt == nil
        VStack(alignment: .leading, spacing: 1) {
            Text(words.value).font(.callout.weight(level == .low || level == .empty ? .medium : .regular)).monospacedDigit()
                .foregroundStyle(level == nil || level == .empty && isExtra ? Color.quiet : level == .empty ? .stateText(.systemYellow) : .primary)
            if case .percent(let left) = limit.value(store.now), left > 0, !isExtra {
                // Grey: the mark and the words have the colour of the state.
                ProgressView(value: left, total: 100).progressViewStyle(.linear).tint(Color.quiet).controlSize(.small).labelsHidden()
                    .frame(width: 80)
            }
            if let line = words.line { Text(line).font(.caption).foregroundStyle(Color.quiet) }
        }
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
