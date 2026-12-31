import AppKit
import AutoGitCore
import Observation
import RoundsUI
import SwiftUI

/// The Workflow page (SET-10): the routes of the event notices as rows, with the status of each from the record, Send
/// Test, and Orca's state. The routes save through `SettingsModel`, so Undo and a change made outside the app work as on
/// the other pages.
@MainActor @Observable
final class WorkflowModel {
    /// Orca's state, from the last check of this page or the last sweep; nil when the command is not Orca's program.
    var orca: Orca.State?
    var notices: [EventNotice] = []
    /// The result of Send Test of each route in this session, by `key`.
    private(set) var tests: [String: RouteStatus] = [:]
    private(set) var testing: Set<String> = []
    var draft: RouteDraft?
    /// The failed notices that the user dismissed from Last Call (`EventNotice.id`). Demo mode keeps them in memory only.
    private(set) var dismissed = Set(Demo.isOn ? [] : UserDefaults.standard.stringArray(forKey: WorkflowModel.dismissedKey) ?? [])
    private static let dismissedKey = "houseRulesDismissedNotices"
    private(set) var bots: [Orca.Bot]?
    let chart = FlowChartState()
    @ObservationIgnored private let store: SharedStore
    /// `AutoGitModel` sets it: starts a sweep of the notices that are not sent.
    @ObservationIgnored var sendEvents: () -> Void = {}

    init(store: SharedStore) { self.store = store }

    static func key(_ r: EventRoute) -> String { r.repo.lowercased() + " " + (r.base ?? "") }

    /// Orca's program for this command: the program itself, Orca's when there is no command yet (Add Owner writes
    /// Orca's), and nil for another program.
    static func orcaProgram(_ command: [String]) -> String? {
        command.isEmpty ? Orca.program : Orca.isOrca(command) ? command[0] : nil
    }

    /// While the page shows: the record and Orca's state now and every 10 s, so a notice that Orca was waiting for shows
    /// as sent.
    func watch() async {
        while !Task.isCancelled {
            await check()
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func check() async {
        reload()
        if Demo.isOn { orca = Demo.orca; return }
        orca = if let p = Self.orcaProgram(loadConfig().0.events.command) { await Orca.state(program: p, env: GitHub.environment) } else { nil }
    }

    /// A change in the record can add or remove a failed notice of Last Call.
    func reload() {
        guard let n = try? store.get().eventNotices(), n != notices else { return }
        notices = n
        save(dismissed: Events.keptDismissals(dismissed, notices: n))
        AutoGitAttention.noteChange()
    }

    /// Dismiss in Last Call: the row and its count in the pill go; the record and the status line in Settings stay.
    func dismiss(_ notice: EventNotice) {
        save(dismissed: dismissed.union([notice.id]))
        AutoGitAttention.noteChange()
    }

    private func save(dismissed new: Set<String>) {
        guard new != dismissed else { return }
        dismissed = new
        if !Demo.isOn { UserDefaults.standard.set(new.sorted(), forKey: Self.dismissedKey) }
    }

    /// One `test` notice to the route's bot, with no record row (SET-10). Demo mode runs nothing.
    func sendTest(_ route: EventRoute) {
        let key = Self.key(route)
        guard !testing.contains(key) else { return }
        testing.insert(key)
        Task {
            let at = Date()
            let command = loadConfig().0.events.command
            let error = Demo.isOn ? nil
                : await Events.send(.test(route, at: at), command: command.isEmpty ? Orca.command : command, env: GitHub.environment)
            tests[key] = .test(at: at, error: error)
            testing.remove(key)
        }
    }

    /// Send Again, and a new bot: the notices of route `index` that are not sent get their tries back, and a sweep
    /// starts.
    func sendAgain(_ index: Int, routes: [EventRoute]) {
        sendAgain(Events.notices(of: index, routes: routes, notices).filter { $0.sentAt == nil })
    }

    func sendAgain(_ unsent: [EventNotice]) {
        store.write { try $0.resetTries(unsent) }
        reload()
        sendEvents()
    }

    /// The bot list loads while the sheet shows.
    func edit(_ index: Int?, routes: [EventRoute]) {
        let route = index.map { routes[$0] }
        draft = RouteDraft(index: index, route: route)
        bots = nil
        Task {
            await loadBots()
            if let d = draft, d.recipient.isEmpty { d.recipient = bots?.first?.recipient ?? "" }
        }
    }

    func loadBots() async {
        let program = Self.orcaProgram(loadConfig().0.events.command) ?? Orca.program
        bots = Demo.isOn ? Demo.bots : await Orca.bots(program: program, env: GitHub.environment)
    }

    /// Saves the reviewer of Auto Review; empty: approve (SET-11). With no bot picked there is nobody to send to.
    func setReviewer(_ recipient: String, settings: SettingsModel) {
        let isBot = !recipient.isEmpty && recipient != ApproveSettings.noBot
        guard recipient != settings.fields.approve.reviewer || (isBot && settings.fields.events.command.isEmpty) else { return }
        do {
            try settings.save { f in
                f.approve.reviewer = recipient
                if isBot, f.events.command.isEmpty { f.events.command = Orca.command }
            }
        } catch {
            return showAlert("Could Not Save Settings", error.localizedDescription)
        }
        let unsent = notices.filter { $0.payload.kind == .review && $0.sentAt == nil }
        if isBot, !unsent.isEmpty { sendAgain(unsent) }
    }

    /// The picker Action (SET-11). The same choice again keeps the bot.
    func setAsksBot(_ asks: Bool, settings: SettingsModel) {
        guard asks == settings.fields.approve.reviewer.isEmpty else { return }
        setReviewer(asks ? ApproveSettings.noBot : "", settings: settings)
    }

    /// Add writes `<owner>/*` and, with no command yet, Orca's command; Edit keeps an empty command, which turns the
    /// events off. The change applies to the routes after the reload of `settings.save`, found by value, so a change made
    /// outside the app stays. A new bot sends the notices of the route that are not sent.
    func save(_ d: RouteDraft, settings: SettingsModel) {
        do {
            let old = d.index.map { settings.fields.events.routes[$0] }
            var route = old ?? EventRoute(repo: "", recipient: "")
            if route.isOwner || old == nil {
                let owner = d.owner.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !owner.isEmpty else { throw ConfigError.empty }
                guard Validation.isValidLogin(owner) else { throw ConfigError.invalidLogin(owner) }
                route.repo = owner + "/*"
            }
            route.recipient = d.recipient
            route.events = EventKind.routable.filter(d.kinds.contains)
            var taken = false, gone = false
            try settings.save { f in
                let j = old.flatMap { f.events.routes.firstIndex(of: $0) }
                gone = old != nil && j == nil
                guard !gone else { return }
                taken = f.events.routes.indices.contains {
                    $0 != j && f.events.routes[$0].repo.caseInsensitiveCompare(route.repo) == .orderedSame
                        && f.events.routes[$0].base == route.base
                }
                guard !taken else { return }
                if let j { f.events.routes[j] = route } else { f.events.routes.append(route) }
                if old == nil, f.events.command.isEmpty { f.events.command = Orca.command }
            }
            guard !gone else { throw ConfigError.invalidEvents("This route changed outside Rounds. Close the sheet and open Edit again.") }
            guard !taken else { throw ConfigError.duplicate(route.name) }
            draft = nil
            let routes = settings.fields.events.routes
            if let old, old.recipient != route.recipient, let i = routes.firstIndex(of: route) { sendAgain(i, routes: routes) }
        } catch {
            d.error = error.localizedDescription
        }
    }
}

/// The values of the Add Owner or Edit sheet.
@MainActor @Observable
final class RouteDraft: Identifiable {
    /// nil: a new owner.
    let index: Int?
    /// The route as it is, for Edit of a route with a full repo or a base: its name shows and its keys stay.
    let fixed: EventRoute?
    var owner: String
    var recipient: String
    var kinds: Set<EventKind>
    var error: String?

    init(index: Int?, route: EventRoute?) {
        self.index = index
        fixed = route?.isOwner == false ? route : nil
        owner = route.map { String($0.repo.split(separator: "/").first ?? "") } ?? ""
        recipient = route?.recipient ?? ""
        kinds = Set(route?.events ?? EventKind.routable)
    }

    var canSave: Bool {
        (fixed != nil || !owner.trimmingCharacters(in: .whitespaces).isEmpty) && !recipient.isEmpty && !kinds.isEmpty
    }
}

extension EventKind {
    var tone: RowMark.Tone {
        switch self {
        case .merged: .merged
        case .blocked: .needsUser
        case .mergeFailed: .failed
        case .test: .muted
        case .review: .ready
        }
    }
}

extension View {
    /// On the page, not on its section: a Form lays a section's modifiers on each row.
    func workflowPage(_ model: WorkflowModel, settings: SettingsModel) -> some View {
        sheet(item: Bindable(model).draft) { RouteSheet(draft: $0, model: model, settings: settings) }
            .task { await model.watch() }
            .onAppear {
                if Demo.editsRoute, model.draft == nil {
                    let routes = settings.fields.events.routes
                    model.edit(routes.isEmpty ? nil : 0, routes: routes)
                }
            }
            // The model outlives the page, so an open sheet would come back with it.
            .onDisappear { model.draft = nil }
    }
}

/// The section Orca bots of the Workflow page.
struct WorkflowSection: View {
    @Bindable var model: WorkflowModel
    @Bindable var settings: SettingsModel
    let focus: FlowFocus

    var body: some View {
        let routes = settings.fields.events.routes
        let orcaWaits = model.orca == .notRunning || model.orca == .notInstalled
        Section {
            if let orca = model.orca, orca != .running { banner(orca) }
            if routes.isEmpty {
                // An empty list says so (DESIGN.md P7).
                Text("No owners").foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            ForEach(routes.indices, id: \.self) { i in row(i, routes: routes, orcaWaits: orcaWaits) }
            HStack {
                Spacer()
                Button("Add Owner…") { model.edit(nil, routes: routes) }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Orca bots")
                Text("Tells a bot when House Rules merges a PR of the owner or cannot merge it, and when your PR has a merge conflict or failing CI. One notice for each change of state.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .flowSetting(.routes, focus)
        }
    }

    private func banner(_ orca: Orca.State) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            described(orca == .notInstalled ? "Orca not found" : "Orca is not running",
                      orca == .notInstalled ? "House Rules keeps each notice. Install Orca to send them."
                          : "House Rules keeps each notice and sends it when Orca opens.", column: false)
                .foregroundStyle(RowMark.Tone.needsUser.textColor)
            if orca == .notRunning {
                Button("Open Orca") { NSWorkspace.shared.open(URL(filePath: Orca.app)) }
            }
        }
    }

    private func row(_ i: Int, routes: [EventRoute], orcaWaits: Bool) -> some View {
        let route = routes[i], key = WorkflowModel.key(route)
        let status = Events.status(of: i, routes: routes, notices: model.notices, orcaWaits: orcaWaits, test: model.tests[key])
        let failed = Events.notices(of: i, routes: routes, model.notices).contains { $0.sentAt == nil && $0.tries > 0 }
        // The buttons share the title line, so the chips and the status line get the full width of the row.
        return VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text("\(route.name) → \(route.recipient)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(failed ? "Send Again" : "Send Test") {
                    if failed { model.sendAgain(i, routes: routes) } else { model.sendTest(route) }
                }
                .disabled(orcaWaits || model.testing.contains(key))
                Toggle("Send notices for \(route.name)", isOn: Binding(get: { route.enabled }, set: { on in update(route) { $0.enabled = on } }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                Menu {
                    Button("Edit…") { model.edit(i, routes: routes) }
                    Button("Send Test") { model.sendTest(route) }.disabled(orcaWaits || model.testing.contains(key))
                    Divider()
                    Button("Remove") { update(route, remove: true) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More commands for \(route.name)")
                .accessibilityLabel("More commands for \(route.name)")
            }
            HStack(spacing: Space.xxs) {
                Text("Sends:").font(.callout).foregroundStyle(.secondary)
                ForEach(route.events, id: \.self) { ChipView(chip: Chip($0.title, tone: $0.tone)).fixedSize() }
            }
            if let line = status.text(when: Self.when) { StatusText(status: status, text: line) }
        }
        .dimmed(!route.enabled)
    }

    /// Changes or removes the route by its value, not its index: a view of a removed row can still run with an old index.
    private func update(_ route: EventRoute, remove: Bool = false, _ change: (inout EventRoute) -> Void = { _ in }) {
        do {
            try settings.save { f in
                guard let j = f.events.routes.firstIndex(of: route) else { return }
                if remove { f.events.routes.remove(at: j) } else { change(&f.events.routes[j]) }
            }
        } catch {
            showAlert("Could Not Save Settings", error.localizedDescription)
        }
    }

    /// "today 13:20", "yesterday 18:02", else the date and the time.
    static func when(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday \(time)" }
        return date.formatted(.dateTime.month(.abbreviated).day()) + " \(time)"
    }
}

/// What Auto Review does with a PR that passes, and the bot that it asks with the status of its notices (SET-11).
struct ReviewerAction: View {
    let model: WorkflowModel
    let settings: SettingsModel

    var asksBot: Binding<Bool> {
        Binding(get: { !settings.fields.approve.reviewer.isEmpty }, set: { model.setAsksBot($0, settings: settings) })
    }

    var body: some View {
        let reviewer = settings.fields.approve.reviewer
        let status = Events.status(of: model.notices.filter { $0.payload.kind == .review },
                                   orcaWaits: model.orca == .notRunning || model.orca == .notInstalled)
        Flow(spacing: Space.xs) {
            Picker("Action", selection: asksBot) {
                Text("Approve It").tag(false)
                Text("Ask a Bot to Review It").tag(true)
            }
            .labelsHidden()
            .fixedSize()
            if !reviewer.isEmpty {
                let bot = BotPicker(title: "Bot", recipient: Binding(get: { reviewer }, set: { model.setReviewer($0, settings: settings) }), bots: model.bots)
                bot.menu
                bot.purpose.padding(.leading, 12).frame(minHeight: 24)
            }
        }
        // A picker in a grouped Form has this much empty room before its text.
        .padding(.leading, -12)
        Text(reviewer.isEmpty ? "House Rules approves it with your GitHub login." : "House Rules approves nothing. The bot reviews with your GitHub login.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if settings.fields.approve.needsBot {
            warning("Pick a bot. Until then, House Rules approves nothing and asks nobody.")
        } else if !reviewer.isEmpty {
            if settings.fields.events.command.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    warning("The event command is empty, so each review waits.")
                    Button("Use Orca") { model.setReviewer(reviewer, settings: settings) }
                }
                .font(.callout)
            } else if let line = status.text(when: WorkflowSection.when) {
                StatusText(status: status, text: line)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(text).foregroundStyle(RowMark.Tone.needsUser.textColor).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }
}

/// The status line of a route or of the reviewer. It wraps; it never truncates.
private struct StatusText: View {
    let status: RouteStatus
    let text: String

    var body: some View {
        let (symbol, tone): (String, RowMark.Tone) = switch status {
        case .sent, .test(_, nil): ("checkmark", .ready)
        case .failed, .test: ("exclamationmark.triangle", .failed)
        case .waiting: ("pause.fill", .needsUser)
        case .off, .none: ("moon.zzz", .muted)
        }
        Label {
            Text(text).foregroundStyle(tone == .muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(tone.textColor))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tone == .muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(tone.color))
        }
        .font(.callout)
    }
}

private struct RouteSheet: View {
    @Bindable var draft: RouteDraft
    let model: WorkflowModel
    let settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(draft.index == nil ? "Add Owner" : "Edit Owner").font(.headline)
                Text("House Rules sends a notice to the bot when it merges or cannot merge a PR of this owner, and when your PR has a merge conflict or failing CI.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                LabeledContent {
                    if let fixed = draft.fixed {
                        Text(fixed.name)
                    } else {
                        TextField("GitHub owner", text: $draft.owner, prompt: Text("Organization or user")).settingField()
                    }
                } label: {
                    described("GitHub owner", "Each repo of this owner.")
                }
                LabeledContent {
                    BotPicker(title: "Bot", recipient: $draft.recipient, bots: model.bots)
                } label: {
                    described("Bot", model.bots == nil ? "Reading the bots of Orca…" : "The Orca bot that gets the notices.")
                }
                LabeledContent {
                    VStack(alignment: .leading) {
                        ForEach(EventKind.routable, id: \.self) { kind in
                            Toggle(kind.title, isOn: Binding(get: { draft.kinds.contains(kind) },
                                                              set: { on in if on { draft.kinds.insert(kind) } else { draft.kinds.remove(kind) } }))
                        }
                    }
                } label: {
                    described("Send for", "The events that send a notice.")
                }
                if let error = draft.error { InvalidValueLine(text: error) }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.draft = nil }.keyboardShortcut(.cancelAction)
                Button(draft.index == nil ? "Add" : "Save") { model.save(draft, settings: settings) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
        }
        .padding(Space.lg)
        .frame(width: 480)
    }
}

/// The bots of Orca. The menu shows names only; the purpose of a bot can be a paragraph, so it wraps under the picker.
struct BotPicker: View {
    let title: String
    @Binding var recipient: String
    let bots: [Orca.Bot]?

    var body: some View {
        VStack(alignment: .trailing, spacing: Space.xxs) {
            menu
            purpose.multilineTextAlignment(.trailing)
        }
    }

    var menu: some View {
        Picker(title, selection: $recipient) {
            ForEach(choices, id: \.recipient) { Text($0.text).tag($0.recipient) }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(choices.isEmpty)
    }

    @ViewBuilder var purpose: some View {
        if let purpose = bots?.first(where: { $0.recipient == recipient })?.specialty, !purpose.isEmpty {
            Text(purpose).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(purpose)
        }
    }

    /// The saved recipient stays in the list when Orca does not list it, so the picker never loses it.
    var choices: [(recipient: String, text: String)] {
        let listed = (bots ?? []).map { ($0.recipient, $0.name) }
        guard !recipient.isEmpty, !listed.contains(where: { $0.0 == recipient }) else { return listed }
        return [(recipient, recipient == ApproveSettings.noBot ? "Choose a Bot" : recipient)] + listed
    }
}
