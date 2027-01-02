import AutoGit
import AutoGitCore
import RoundsCore
import RoundsUI
import Observation
import ServiceManagement
import SwiftUI

@MainActor @Observable
final class SettingsState {
    static let shared = SettingsState()
    /// The hooks file the install sheet previews; nil when the sheet is closed.
    var installTarget: HookTarget?
    /// The page is not scrolled (WIN-5).
    var pageAtTop = true
    var room = ToolbarRoom.wide
    var error: String?
    let recorder = RecorderState()
    var isOpen = false
    /// The page that the Rounds window shows. The last page and the last settings page stay across launches.
    var page: SettingsPage {
        didSet {
            guard page != oldValue else { return }
            endEditing()
            defaults.set(page.rawValue, forKey: Self.pageKey)
            leavePage()
            if !page.isList {
                lastSettingsPage = page
                defaults.set(page.rawValue, forKey: Self.settingsPageKey)
            }
        }
    }
    private(set) var lastSettingsPage: SettingsPage
    /// While a settings page shows, the session window stays open, so changes show in it as they are made.
    var holdsSessionWindow: Bool { isOpen && !page.isList }
    /// The borderless button or menu under the pointer (a play button, a status menu, More actions), which then shows the grey hover fill.
    var hoveredButton: String?
    /// The Linear key as the user types it; cleared once saved (the key itself lives only in the Keychain).
    var linearKey = ""
    /// The sheet that asks for the Linear key shows.
    var linearSheet = false
    /// The channel the push sheet sets up; nil when the sheet is closed.
    var pushSheet: PushChannel?
    /// The push values as the user types them; cleared at any close (the values live only in the Keychain).
    var pushValues: [String: String] = [:]
    /// The Connect sheet checks the values with the service before it saves them.
    var pushChecking = false
    var pushError: String?
    let quota = QuotaPageState()
    @ObservationIgnored private let defaults: UserDefaults

    static let windowID = "rounds"
    static let pageKey = "windowPage"
    static let settingsPageKey = "windowSettingsPage"

    init(defaults: UserDefaults = appDefaults, houseRules: Bool = AutoGitFeature.isEnabled) {
        self.defaults = defaults
        page = .saved(defaults.string(forKey: Self.pageKey), houseRules: houseRules)
        lastSettingsPage = .savedSettings(defaults.string(forKey: Self.settingsPageKey), houseRules: houseRules)
    }

    /// Opens the Rounds window, or brings it forward, at a page; with none, at the page it showed last.
    func show(_ page: SettingsPage? = nil) {
        self.page = (page ?? self.page).shown(houseRules: AutoGitFeature.isEnabled)
        // A demo takes the focus only with `--demo-key`, so a screenshot check takes no keystrokes.
        if !Demo.isOn || Demo.takesFocus { NSApp.activate(ignoringOtherApps: true) }
        EnvironmentValues().openWindow(id: Self.windowID)
    }

    func showSettings() { show(lastSettingsPage) }

    /// A number field saves its text only when its editing ends, which a page that goes does not do.
    private func endEditing() {
        guard let window = NSApp?.windows.first(where: { $0.identifier?.rawValue == Self.windowID }), window.firstResponder is NSText else { return }
        window.makeFirstResponder(nil)
    }

    /// A page goes: another page shows, or the window closed. A key typed but not saved does not stay in memory.
    func leavePage() {
        recorder.stop()
        // Two pages have a recorder; its message belongs to the page that goes.
        recorder.message = nil
        // View menu keys change the page under an open sheet.
        (installTarget, linearSheet, pushSheet) = (nil, false, nil)
        linearKey = ""
        pushValues = [:]
        quota.closeSheet()
        HistoryState.shared.close()
    }
}

/// The pages of the Rounds window (spec 5.4), each with a title and one line on what it is for. `PageRow` puts them in the
/// sidebar and its tabs. The raw value is the saved page, so it never changes.
enum SettingsPage: String, CaseIterable, Identifiable {
    /// The pull request lists (spec 8). The House Rules module owns their names and views; the raw values are the same.
    case myPRs = "my-prs", activity, merged
    /// What each AI account has left (spec 2.12).
    case quota = "ai-quota"
    case general, pill, awake = "keep-awake", dark = "dark-screens", filters, agents, organizations, tickets, notifications, history, keys
    /// The House Rules pages (spec 8). The House Rules module owns their names and forms; the raw values are the same.
    case autoGit = "house-rules", autoApprove = "auto-approve", autoMerge = "auto-merge", workflow
    var id: Self { self }

    /// Not a settings page.
    var isList: Bool { self == .quota || listPage != nil }
    var listPage: Page? { Page(rawValue: rawValue) }
    var autoGitPage: AutoGitSettingsPage? { AutoGitSettingsPage(rawValue: rawValue) }

    /// The page itself, or the nearest page that shows: with House Rules off, there is no pull request list and no rule page.
    func shown(houseRules on: Bool) -> SettingsPage {
        switch self {
        case .myPRs, .activity, .merged: on ? self : .general
        case .autoApprove, .autoMerge, .workflow: on ? self : .autoGit
        default: self
        }
    }

    /// The page that the window opens at, from its saved name. The first page is My PRs, or General with House Rules off.
    static func saved(_ name: String?, houseRules on: Bool) -> SettingsPage {
        (name.flatMap(Self.init) ?? .myPRs).shown(houseRules: on)
    }

    static func savedSettings(_ name: String?, houseRules on: Bool) -> SettingsPage {
        guard let page = name.flatMap(Self.init), !page.isList else { return .general }
        return page.shown(houseRules: on)
    }

    var title: String {
        switch self {
        case .myPRs, .activity, .merged: listPage?.title ?? ""
        case .quota: "AI Quota"
        case .general: "App"
        case .pill: "Pill"
        case .awake: "Keep Awake"
        case .dark: "Dark Screens"
        case .filters: "Filters"
        case .agents: "Sources"
        case .organizations: "Organizations"
        case .tickets: "Tickets"
        case .notifications: "Notifications"
        case .history: "History"
        case .keys: "Keys"
        case .autoGit, .autoApprove, .autoMerge, .workflow: autoGitPage?.title ?? ""
        }
    }

    var summary: String {
        switch self {
        case .myPRs, .activity, .merged: ""
        case .quota: "What each AI account has left."
        case .general: "How Rounds starts, opens sessions and opens its window."
        case .pill: "The pill at the screen edge and the window it opens."
        case .awake: "Stops the sleep of the Mac and its displays."
        case .dark: "Black screens while you control this Mac from another Mac."
        case .filters: "What Last Call counts, and when a session is Aged."
        case .agents: "Where the live state of each session comes from."
        case .organizations: "Which projects may send session information, and to which service."
        case .tickets: "Shows the Linear and GitHub issues of each session."
        case .notifications: "Sounds on this Mac, and remote messages when you are away."
        case .history: "When agents waited for you, today or in the last 7 or 30 days."
        case .keys: "Keyboard shortcuts in the session window."
        case .autoGit, .autoApprove, .autoMerge, .workflow: autoGitPage?.summary ?? ""
        }
    }
}

/// How much the toolbar over the page has room for (WIN-2).
enum ToolbarRoom: Int, Comparable {
    /// The tabs are a pop-up menu, also with House Rules off.
    case small
    /// The tabs are a pop-up menu beside the state of Automation.
    case medium
    /// The name of Automation goes, and the tabs stay.
    case narrow
    case wide

    /// Each limit has room for the longest state ("Stopped, failed" with Start…), the widest tabs and the buttons of each page. With a
    /// lower limit, the tabs go and no menu takes their place. The default window has 730 pt. A test measures the real widths.
    static let tabs: CGFloat = 640, name: CGFloat = 720

    init(_ width: CGFloat) { self = width < 430 ? .small : width < Self.tabs ? .medium : width < Self.name ? .narrow : .wide }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct SettingsView: View {
    let model: AppModel
    @Bindable var state: SettingsState
    @Bindable private var drawer = DrawerSettings.shared
    @Bindable private var updater = Updater.shared
    @Bindable var push = PushStore.shared
    var organizations = OrganizationSettingsState.shared
    /// House Rules is off until the user turns it on, on its page (spec 8). Read here so that the sidebar follows the switch.
    @AppStorage(AutoGitFeature.enabledKey) private var autoGit = false
    @FocusState private var sidebarFocused: Bool

    /// Demo mode reads no setting: House Rules is on there only for one of its scenes.
    private var houseRules: Bool { Demo.isOn ? AutoGitFeature.isEnabled : autoGit }

    /// Every page in one sidebar (spec 5.4).
    var body: some View {
        let shown = state.page.shown(houseRules: houseRules), row = shown.row
        NavigationSplitView {
            // A stack, not safe-area insets: the list draws its rows under a transparent inset.
            VStack(spacing: 0) {
                // A click on the empty part of the list keeps the page.
                ScrollViewReader { scroll in
                    List(selection: Binding<SettingsPage?>(get: { row.id }, set: { if let page = $0 { open(page.row) } })) {
                        ForEach(PageRow.shown(houseRules: houseRules)) { row in
                            Label(row.title, systemImage: row.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                                // The list does not report a click on the row that is already selected.
                                .simultaneousGesture(TapGesture().onEnded { open(row) })
                                .badge(row.id == .myPRs ? AutoGitFeature.myPRsCount : 0)
                        }
                    }
                    .focused($sidebarFocused)
                    // In a low window, the row of a page that opens from a menu or the pill can be out of view.
                    .onChange(of: row.id) { _, id in scroll.scrollTo(id) }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { _ in scroll.scrollTo(row.id) }
                }
                Signature()
            }
            .navigationSplitViewColumnWidth(230)
        } detail: {
            Group {
                if let list = shown.listPage {
                    AutoGitListPage(page: list)
                } else if shown == .quota {
                    QuotaView(store: .shared, state: state.quota)
                } else {
                    settings(shown)
                }
            }
            .environment(\.rowTitle, row.hasTabs ? row.title : nil)
            // The window title names the row for Mission Control; the page shows its own title.
            .navigationTitle(row.title).toolbar(removing: .title)
            // Outside the page, so a change of the tab keeps the keyboard focus on the tabs.
            .toolbar {
                if houseRules { AutoGitToolbarItem(isNarrow: state.room != .wide) }
                let tabs = row.tabs(houseRules: houseRules)
                if tabs.count > 1 {
                    let isMenu = houseRules ? state.room <= .medium : state.room == .small
                    // Two items, as for Automation.
                    if isMenu { pageTabs(row, tabs, shown, isMenu: true) } else { pageTabs(row, tabs, shown, isMenu: false) }
                }
            }
            // With no sidebar, the window buttons take 140 pt.
            .onGeometryChange(for: ToolbarRoom.self) { ToolbarRoom($0.frame(in: .global).maxX - max($0.frame(in: .global).minX, 140)) } action: { state.room = $0 }
            // Do not hide the toolbar background: the system then draws no scroll edge, a hard one included (WIN-5).
            // A hard edge draws its line also at rest, so a page at its top has the automatic one.
            .scrollEdgeEffectStyle(state.pageAtTop ? .automatic : .hard, for: .top)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y <= -$0.contentInsets.top } action: { state.pageAtTop = $1 }
        }
        // The window resizes from this minimum (its scene uses .contentMinSize).
        .frame(minWidth: 600, minHeight: 456)
        .background { if Demo.isOn { DemoWindow() } }
        .sheet(item: $state.installTarget) { installSheet($0) }
        // Cancel or any other close clears a key typed but not saved.
        .sheet(isPresented: $state.linearSheet, onDismiss: { state.linearKey = "" }) { linearSheet }
        .sheet(item: $state.pushSheet, onDismiss: { (state.pushValues, state.pushChecking, state.pushError) = ([:], false, nil) }) { pushSheet($0) }
        .sheet(isPresented: Bindable(state.quota).sheet, onDismiss: state.quota.closeSheet) { QuotaConnectionSheet(store: .shared, state: state.quota) }
        .onChange(of: houseRules, initial: true) { _, on in
            state.page = state.page.shown(houseRules: on)
            // The tabs show the state of each rule before its page opens.
            if on { AutoGitFeature.loadRules() }
        }
        .onAppear {
            // A regular app while the window is open: the menu bar shows Rounds, with a Dock icon (spec 5.4).
            if Demo.pages == nil { NSApp.setActivationPolicy(.regular) }
            if !Demo.isOn || Demo.takesFocus { NSApp.activate(ignoringOtherApps: true) }
            state.isOpen = true
            // Else a window that opens at a settings page puts the keyboard focus in the page's first text field.
            sidebarFocused = true
        }
        .onChange(of: state.holdsSessionWindow) { _, settings in
            guard settings else { return }
            model.refreshHookStatus()
            // gh may be installed or signed in since the last check.
            if case .signedIn = TicketStore.shared.githubStatus {} else { TicketStore.shared.checkGitHub() }
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
            state.isOpen = false
            state.leavePage()
            if state.page == .history { model.cancelOpen() }
        }
    }

    private func pageTabs(_ row: PageRow, _ tabs: [SettingsPage], _ shown: SettingsPage, isMenu: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            PageTabs(row.title, tabs.map { $0.tab() }, selection: Binding(get: { shown }, set: { state.page = $0 }), isMenu: isMenu).id(row.id)
        }
        .visibilityPriority(.high)
    }

    /// A row opens its first tab.
    private func open(_ row: PageRow) { state.page = row.id.shown(houseRules: houseRules) }

    @ViewBuilder func settings(_ shown: SettingsPage) -> some View {
        switch shown {
        case .myPRs, .activity, .merged, .quota: EmptyView()
        case .general: page(.general) { general }
        case .pill: page(.pill) { pill }
        case .awake: page(.awake) { KeepAwakeSettings(state: state) }
        case .dark: page(.dark) { DarkScreensSettings(recorder: state.recorder) }
        case .filters: page(.filters) { filters }
        case .agents: page(.agents) { sources }
        case .organizations: OrganizationSettingsView(model: model)
        case .tickets: page(.tickets) { tickets }
        case .notifications: page(.notifications) { notifications }
        case .history:
            // The data loads when the page opens and goes when it closes.
            page(.history) { HistorySections(model: model, state: HistoryState.shared) }
                .onAppear { HistoryState.shared.open() }
                .onDisappear {
                    HistoryState.shared.close()
                    model.cancelOpen()
                }
        case .keys: page(.keys) { keys }
        case .autoGit, .autoApprove, .autoMerge, .workflow: AutoGitSettings(page: shown.autoGitPage ?? .autoGit)
        }
    }

    /// Opens a new GitHub issue with the versions filled in (spec 5.4).
    private func reportBug() {
        Task {
            let herdr = await Self.version(of: URL.homeDirectory.appending(path: ".local/bin/herdr").path)
            NSWorkspace.shared.open(Self.bugReportURL(herdr: herdr))
        }
    }

    /// github.com/HenryQW/rounds/issues/new with the Rounds, macOS, Claude, Codex and herdr versions in the body.
    private static func bugReportURL(herdr: String) -> URL {
        let info = Bundle.main.infoDictionary ?? [:]
        func app(_ url: URL?) -> String {
            url.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "not found"
        }
        let body = """
            **Versions**
            - Rounds \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))
            - macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
            - Claude \(app(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")))
            - Codex \(app(URL(string: "codex://").flatMap(NSWorkspace.shared.urlForApplication(toOpen:))))
            - herdr \(herdr)

            **What happened**


            **Steps to reproduce**

            """
        var components = URLComponents(string: "https://github.com/HenryQW/rounds/issues/new")!
        components.queryItems = [URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body)]
        return components.url!
    }

    /// The first line `--version` prints; "not found" when the command is not there or fails, empty after 2 s.
    nonisolated static func version(of executable: String, timeout: Duration = .seconds(2)) async -> String {
        do {
            let out = try await Shell.run(executable, ["--version"], timeout: timeout)
            guard out.status == 0 else { return "not found" }
            return out.out.split(separator: "\n").first.map(String.init) ?? ""
        } catch is Shell.Timeout { return "" } catch { return "not found" }
    }

    private func page(_ page: SettingsPage, @ViewBuilder _ content: () -> some View) -> some View {
        SettingsPageForm(page.title, page.summary, content: content)
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle(isOn: Binding(
                get: { SMAppService.mainApp.status == .enabled },
                set: { on in
                    do {
                        try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        state.error = nil
                    } catch {
                        state.error = "Open at login: \(error.localizedDescription)"
                    }
                })) {
                described("Open at login", "Start Rounds when you log in to your Mac.")
            }
            Picker(selection: $drawer.openClicks) {
                Text("Single Click").tag(1)
                Text("Double-Click").tag(2)
            } label: {
                described("Open a session with", "How a click on a row opens its session.")
            }
            .help("Opens the session in Claude, Codex, herdr or Orca. With Double-Click, a single click only selects the row.")
            LabeledContent {
                ShortcutRecorder(shortcut: HotkeyManager.shared.current, state: state.recorder) { HotkeyManager.shared.register($0) }
            } label: {
                described("Session window shortcut", "Opens or closes the session window.")
            }
            .help("Works in any app. With no shortcut, open the window from the pill.")
        } footer: {
            footer(state.error ?? state.recorder.message)
        }
        Section {
            LabeledContent {
                Button("Check for Updates…", action: Updater.shared.check)
            } label: {
                described("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", "Look for a new version now.")
            }
            Toggle(isOn: $updater.automaticChecks) {
                described("Check for updates automatically", "Look for a new version once a day.")
            }
            Toggle(isOn: $updater.automaticInstall) {
                described("Install updates automatically", "Download a new version and install it when Rounds quits.")
            }
            .disabled(!updater.automaticChecks)
            Picker(selection: $updater.channel) {
                Text("Stable").tag(Updater.Channel.stable)
                Text("Beta").tag(Updater.Channel.beta)
            } label: {
                described("Update channel", "Beta: a build of each change on the main branch. It can have bugs.")
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Updates")
        }
        Section {
            LabeledContent {
                Button("Report a Bug", action: reportBug)
            } label: {
                described("Problem reports", "Opens a GitHub issue with the versions.")
            }
        }
    }

    private var pill: some View {
        Section {
            Picker(selection: $drawer.edge) {
                ForEach(DrawerEdge.allCases, id: \.self) { Text($0.label).tag($0) }
            } label: {
                described("Screen edge", "The edge where the pill shows.")
            }
            LabeledContent {
                // Any value typed in the field, or 0.05 s steps with the arrows; kept inside the range.
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    TextField("", value: Binding(get: { drawer.delay },
                                                 set: { drawer.delay = min(max($0, DrawerSettings.delayRange.lowerBound), DrawerSettings.delayRange.upperBound) }),
                              format: .number.precision(.fractionLength(0...2)))
                        .numberField().accessibilityLabel("Seconds")
                    Text("s")
                    Stepper("", value: $drawer.delay, in: DrawerSettings.delayRange, step: 0.05).labelsHidden()
                }
            } label: {
                described("Close the window after", "Time after the pointer leaves the window.")
            }
            .help("How long the session window stays open after the pointer leaves it or you go to another app.")
            Toggle(isOn: Binding(get: { model.seenStopsAlert }, set: { model.seenStopsAlert = $0 })) {
                described("Stop the alert for opened sessions", "An opened wait stops the pill ringing.")
            }
            .help("When you open a session, its row dot becomes a ring. An opened result leaves Last Call; an opened wait stays there, but the pill no longer rings for it. When this is off, the pill rings until you answer, and results stay until their state changes.")
            LabeledContent {
                let ids = Set(drawer.displays.map(\.id))
                if !drawer.displaysOff.isDisjoint(with: ids) {
                    Button("Select All") { drawer.displaysOff.subtract(ids) }
                }
            } label: {
                described("Show the pill on", "The displays that show the pill.")
            }
            .help("When no selected display is connected, the built-in display shows the pill.")
            ForEach(drawer.displays) { display in
                Toggle(display.name, isOn: Binding(get: { !drawer.displaysOff.contains(display.id) },
                                                   set: { on in
                                                       if on { drawer.displaysOff.remove(display.id) } else { drawer.displaysOff.insert(display.id) }
                                                   }))
                // With the style of the rows, the box goes to the right edge. A check box is at the left of its name (DESIGN.md).
                .toggleStyle(.checkbox).labeledContentStyle(.automatic)
            }
        } footer: {
            footer(nil, help: "Right-click the pill for Keep Mac Awake, Darken Screens, Settings, Check for Updates and Quit. Hold ⌘ and drag the pill to move it along the edge.")
        }
    }

    /// What Last Call counts and when a session is Older (spec 3.2): `AppModel.lastCall`.
    private var filters: some View {
        Section {
            Toggle(isOn: Binding(get: { model.lastCall.subAgents }, set: { model.lastCall.subAgents = $0 })) {
                described("Count subagents in Last Call", "Codex, herdr, pi and Orca subagents.")
            }
            .help("When this is off, the agent that started a subagent handles its result and asks you itself.")
            LabeledContent {
                let days = model.lastCall.agedHours % 24 == 0
                let count = Binding(get: { days ? model.lastCall.agedHours / 24 : model.lastCall.agedHours },
                                    set: { model.lastCall.agedHours = min(max($0, 1), 99) * (days ? 24 : 1) })
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    TextField("", value: count, format: .number)
                        .numberField().accessibilityLabel("Time")
                    Stepper("", value: count, in: 1...99).labelsHidden()
                    Picker("", selection: Binding(get: { days }, set: { model.lastCall.agedHours = count.wrappedValue * ($0 ? 24 : 1) })) {
                        Text("Hours").tag(false)
                        Text("Days").tag(true)
                    }
                    .labelsHidden().fixedSize()
                }
            } label: {
                described("Move to Aged after", "No activity for this long.")
            }
            .help("Aged sessions show under the Aged tile and in search. A session that runs, needs input or failed does not age. In Codex and pi, it becomes Offline after this time.")
        } footer: {
            footer(nil, help: "Right-click Last Call for Mark All as Seen.")
        }
    }

    private var keys: some View {
        Section {
            ForEach(Self.cheatsheet, id: \.action) { item in
                LabeledContent { keycaps(item.keys) } label: { Text(item.action) }
            }
        } footer: {
            footer(nil, help: "The keys work while the session window is in front.")
        }
    }

    private var sources: some View {
        Section {
            hookRow(.claude, "Claude Code", "Sessions in the Code tab.", found: true)
                .help("Sessions from the Claude desktop app's Code tab, with live state from async hooks in ~/.claude/settings.json. Remove Hooks turns this agent off. Return opens a session through a claude:// link; if Claude only comes to the front, turn on its entry points setting.")
            hookRow(.codex, "Codex", "Threads, state from hooks.", found: model.codexInstalled)
                .help("Hooks in ~/.codex/hooks.json; Codex asks you to review new hooks. Remove Hooks turns this agent off; without hooks, Rounds reads the thread files, with no waiting state. Return opens the thread in the Codex app.")
            hookRow(.pi, "pi", "Sessions, state from an extension.", found: model.piInstalled)
                .help("An extension in ~/.pi/agent/extensions/rounds.ts writes each session's state; pi loads it at its next start. Remove Extension turns this agent off. A session that also runs in herdr shows once, as the herdr agent. Return brings its terminal to the front, or resumes it in a new window.")
            integrationRow("herdr", "Agents from herdr's socket.", logo: Badge.origin("herdr", size: 18)) {
                switch model.herdrConnection {
                case .connected(let n): statusLabel(n == 1 ? "1 agent" : "\(n) agents", .green)
                case .notRunning: statusLabel("Not running", .gray)
                case .notInstalled: statusLabel("Not found", .gray)
                }
            }
                .help("The agents herdr runs, from its socket. While herdr is not running, this agent is off. For pi states, run herdr integration install pi. Return focuses the agent in herdr.")
            integrationRow("Orca", "Chats with your Orca bots." + (model.orcaAway.isEmpty ? "" : "\n" + model.orcaAway.joined(separator: " ")), logo: Badge.origin("orca", size: 18)) {
                HStack(spacing: Space.sm) {
                    if model.orcaOn {
                        switch model.orcaStatus {
                        case .notFound: statusLabel("Not found", .gray)
                        case .notRunning: statusLabel("Orca is not running.", .gray)
                        case .checking: statusLabel("Checking", .gray)
                        case .noAnswer: statusLabel("Orca did not answer.", .orange)
                        case .noItems: statusLabel("Orca Items did not load.", .orange)
                        case .connected(let n): statusLabel(n == 1 ? "1 chat" : "\(n) chats", .green)
                        }
                    }
                    Toggle("Orca", isOn: Binding(get: { model.orcaOn }, set: { model.orcaOn = $0 })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }
                .help("Reads your bot chats and the Items that need you from the Orca app. A worker that a chat starts shows under it while the worker runs. Return opens the chat in Orca.")
        } footer: {
            footer(model.hookError ?? model.codexError ?? model.codexHookError)
        }
    }

    /// Where the ticket marks get titles and states (spec 2.8): the Linear key, kept in the Keychain, and the gh sign-in.
    /// While House Rules is on, the Linear set-up of its pull request links is under the Linear row (spec 5.4).
    @ViewBuilder private var tickets: some View {
        let store = TicketStore.shared
        let linear: (line: String, problem: Bool) = switch store.linearStatus {
        case _ where store.linearKeychainError != nil: ("Could not access Keychain.", true)
        case .connected(let workspace) where store.hasLinearKey: ("Issues in \(workspace).", false)
        case .invalidKey where store.hasLinearKey: ("Linear did not accept the key.", true)
        default: ("Titles and states of issues.", false)
        }
        let github: (line: String, problem: Bool) = switch store.githubStatus {
        case .signedIn(let user): ("Your gh account is \(user).", false)
        case .notSignedIn: ("Run \(GitHubState.loginCommand) in a shell.", true)
        case .notFound: ("Install it with \(GitHubState.installCommand).", true)
        case .offline, nil: ("Uses the gh command line tool.", false)
        }
        let linearRow = integrationRow("Linear", linear.line, problem: linear.problem, logo: serviceLogo("linear", Self.linearColor)) {
            if store.linearKeyBusy {
                statusLabel("Checking Keychain", .gray)
            } else if store.hasLinearKey {
                let (word, color): (String, Color) = switch store.linearStatus {
                case .connected: ("Connected", .green)
                case .invalidKey: ("Key not valid", .orange)
                case .offline: ("Offline", .gray)
                // A saved key waits for its first answer.
                case .noKey: ("Checking", .gray)
                }
                statusMenu("Linear", word, color) {
                    Button("Change Key…") { state.linearSheet = true }
                    Button("Remove Key") { store.removeLinearKey() }
                }
            } else if store.linearKeychainError == .read {
                Button("Try Again") { store.retryLinearKey() }
            } else {
                Button("Connect…") { state.linearSheet = true }
            }
        }
        .onAppear { store.prepareOrganizationDestinations() }
        .help("Make a personal API key in Linear: Settings, Account, Security and access. Read permission is enough. Rounds sends Linear only branch names, PR links and issue IDs. The key stays in your Keychain.")
        let githubRow = integrationRow("GitHub", github.line, problem: github.problem, logo: serviceLogo("github", Self.githubColor)) {
            let status: (word: String, color: Color)? = switch store.githubStatus {
            case .signedIn: ("Signed in", .green)
            case .notSignedIn: (GitHubState.notSignedInText, .orange)
            case .notFound: (GitHubState.notFoundText, .orange)
            case .offline: ("Offline", .gray)
            // The launch check has not answered yet.
            case nil: nil
            }
            if let status {
                statusMenu("GitHub", status.word, status.color) { Button("Check Again") { store.checkGitHub() } }
            } else {
                statusLabel("Checking", .gray)
            }
        }
        .help("Rounds runs gh from Homebrew, ~/.local/bin or your PATH; sign in with gh auth login. It sends GitHub only repository names and PR and issue numbers.")
        let errors = footer(store.linearPermissionError ?? store.linearKeychainError?.rawValue)
        // Demo mode reads no setting: House Rules is on there only when the demo asks for it.
        if Demo.isOn ? AutoGitFeature.isEnabled : autoGit {
            // Each service has one set-up: what House Rules needs from Linear is under the Linear row.
            Section { linearRow } footer: { errors }
            AutoGitLinearSettings(connectedWorkspace: store.connectedWorkspace)
            Section { githubRow }
        } else {
            Section { linearRow; githubRow } footer: { errors }
        }
    }

    private static let soundStates: [(SessionState, Color)] = [(.needsInput, .orange), (.failed, .red), (.ready, .green)]

    /// One rule in three steps (spec 5.4): which states count, the sound at once, and the message when the user is away.
    @ViewBuilder private var notifications: some View {
        let connected = !push.channels.isEmpty
        let (atOnce, away) = Self.steps(push, organizations)
        Section {
            VStack(alignment: .leading, spacing: 0) {
                RuleStepView(RuleStep(.init("bell.badge.fill", .start, "When"), []), next: atOnce) {
                    RuleRow("Session") {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("Sound at once").frame(width: Self.soundColumn, alignment: .leading)
                            Text("Message if away")
                        }
                        .foregroundStyle(.secondary)
                    }
                    ForEach(Self.soundStates, id: \.0) { s, color in stateRow(s, color, connected: connected) }
                }
                RuleStepView(atOnce, next: away) {
                    RuleRow("Play sounds") {
                        Toggle("Play sounds", isOn: $push.sounds).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        explanation("On this Mac, when a session comes into Your Turn.")
                    }
                }
                RuleStepView(away, next: nil) {
                    RuleRow("After") {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                            TextField("Minutes away", value: Binding(get: { push.awayMinutes }, set: { push.awayMinutes = min(max($0, 0), 60) }), format: .number)
                                .numberField()
                                .accessibilityLabel("Minutes away")
                            Text("min")
                            Stepper("Minutes away", value: $push.awayMinutes, in: 0...60).labelsHidden()
                            explanation("with no key or pointer input.")
                        }
                    }
                    ForEach(PushChannel.allCases) { channelRow($0) }
                }
            }
        }
        // The notice of House Rules, only while it is on (spec 5.4).
        AutoGitNotificationSettings()
    }

    /// At once and Away: green only when a sound can play or a message can go out (`PushStore.check`).
    static func steps(_ push: PushStore, _ organizations: OrganizationSettingsState) -> (atOnce: RuleStep, away: RuleStep) {
        func nothing(_ title: String, _ text: String, _ reason: String, _ phrase: String) -> [RuleStep.Outcome] {
            [.init(.init("forward.fill", .skipped, title, phrase: phrase), text, reasons: [reason])]
        }
        let silent = push.soundNames.values.allSatisfy(\.isEmpty)
        let atOnce = RuleStep(.init("speaker.wave.2.fill", .done, "At once", isOff: !push.sounds || silent), !push.sounds || !silent ? [] :
            nothing("No sound", "until you choose a sound for a session state", "each sound is None", "Choose a sound for a session state."))
        let noMessage = push.channels.isEmpty
            ? nothing("No message", "until you connect a service", "no service is connected", "Connect Telegram or Bark.")
            : push.states.isEmpty
            ? nothing("No message", "until you check Send for a session state", "no session state has Send", "Check Send for a session state.") : []
        let works = push.channels.contains { problem($0, push, organizations)?.stops != true }
        return (atOnce, RuleStep(.init("paperplane.fill", works ? .done : .needsYou, "Away", isOff: !noMessage.isEmpty), noMessage))
    }

    /// What is wrong with a connected service. `stops`: Away does not count it as a service that works.
    static func problem(_ channel: PushChannel, _ push: PushStore, _ organizations: OrganizationSettingsState) -> (word: String, text: String, stops: Bool)? {
        let status = push.status(of: channel)
        guard status != .notSet else { return nil }
        // While the rules are loaded, `error` is that of an edit on the Organizations page.
        if let blocked = organizations.loaded ? organizations.brokenRules : organizations.error { return ("Blocked", blocked, true) }
        if !organizations.allows(channel, destinations: push.organizationDestinations) {
            return ("Blocked", "No organization with a project allows \(channel.title). Change it in Organizations.", true)
        }
        guard case .failed(let text) = status else { return nil }
        return text == PushStore.unsaved ? ("Not saved", text, false) : ("Send failed", text, true)
    }

    /// The width of the sounds, so the check boxes make one column under their name.
    private static let soundColumn: CGFloat = 176

    /// A state with its sound and its message.
    private func stateRow(_ s: SessionState, _ color: Color, connected: Bool) -> some View {
        let name = push.soundNames[s] ?? "", id = "play-\(s.rawValue)"
        return RuleRow(s.title, dot: color) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Picker("Sound for \(s.title)", selection: Binding(get: { name }, set: { push.soundNames[s] = $0 })) {
                        Text("None").tag("")
                        ForEach(PushStore.soundList, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .frame(width: 124, alignment: .leading)
                    Button { push.play(name) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.borderless)
                        .padding(4)
                        .hoverFill(state.hoveredButton == id)
                        .onHover { if $0 { state.hoveredButton = id } else if state.hoveredButton == id { state.hoveredButton = nil } }
                        .help("Play")
                        .accessibilityLabel("Play the sound for \(s.title)")
                        .disabled(name.isEmpty)
                }
                .disabled(!push.sounds)
                .frame(width: Self.soundColumn, alignment: .leading)
                Toggle("Send", isOn: Binding(get: { push.states.contains(s) }, set: { if $0 { push.states.insert(s) } else { push.states.remove(s) } }))
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Send a message for \(s.title)")
                    // It has no effect yet, but the choice stays open.
                    .opacity(connected ? 1 : 0.5)
            }
        }
    }

    /// A service that sends the message: its status menu or Connect…, and what it does or what is wrong.
    private func channelRow(_ channel: PushChannel) -> some View {
        let problem = Self.problem(channel, push, organizations)
        return RuleRow(channel.title) {
            HStack(spacing: Space.xs) {
                serviceLogo(channel.rawValue, Self.color(channel.color)).frame(width: 18, height: 18).accessibilityHidden(true)
                if push.status(of: channel) == .notSet {
                    Button("Connect…") { state.pushSheet = channel }.accessibilityLabel("Connect \(channel.title)…")
                } else {
                    statusMenu(channel.title, problem?.word ?? "Connected", problem == nil ? .green : .orange) {
                        Button("Send Test") { push.sendTest(channel) }
                        Button("Change…") { state.pushSheet = channel }
                        Button("Remove") { push.remove(channel) }
                    }
                    .fixedSize()
                }
                if problem == nil { explanation(channel.line) }
            }
            if let problem {
                NoteLine(problem.text, .needsUser)
            }
        }
        .help("Rounds sends the state, the session title, the detail and the folder name to Telegram, or to the Bark server and from there to Apple. Never prompt text. The values stay in your Keychain.")
    }

    private func explanation(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).explanationWidth()
    }

    /// An agent row with hooks or an extension: Install… opens the preview sheet; a problem shows its repair action
    /// and a secondary removal menu. An agent not on the Mac shows "Not found".
    private func hookRow(_ target: HookTarget, _ title: String, _ explanation: String, found: Bool) -> some View {
        let status = model.hookStatus(target)
        let remove = target == .pi ? "Remove Extension" : "Remove Hooks"
        var line = explanation, problem = false
        if found, case .wrongPath = status {
            (line, problem) = (target == .pi ? "The extension is out of date." : "Hooks point to an old path.", true)
        }
        // The target's name is its logo's name.
        return integrationRow(title, line, problem: problem, logo: Badge.origin("\(target)", size: 18)) {
            switch found ? status : nil {
            case .installed:
                statusMenu(title, "Installed", .green) { Button(remove) { run { try model.removeHooks(target) } } }
            case .wrongPath:
                HStack {
                    Menu {
                        Button(remove) { run { try model.removeHooks(target) } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .padding(4)
                    .hoverFill(state.hoveredButton == title)
                    .onHover { if $0 { state.hoveredButton = title } else if state.hoveredButton == title { state.hoveredButton = nil } }
                    .help("More actions for \(title)")
                    .accessibilityLabel("More actions for \(title)")
                    Button(target == .pi ? "Update Extension" : "Repair Hooks") { run { try model.installHooks(target) } }
                }
            case .missing: Button("Install…") { state.installTarget = target }
            case nil: statusLabel("Not found", .gray)
            }
        }
    }

    /// A row of the Agents and Tickets pages (spec 5.4), as Linear shows its connections: the logo in a hairline tile;
    /// the name and one line on what it does, or in orange what is wrong; and at the end the row's control. The row
    /// takes the full width, with no label column.
    private func integrationRow(_ title: String, _ line: String, problem: Bool = false, logo: some View,
                                @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: Space.sm) {
            logoTile(logo)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                // Two lines, for a narrow window. A long workspace or account name ends in "…".
                Text(line).font(.callout).foregroundStyle(problem ? Color.orange : .secondary)
                    .lineLimit(problem ? nil : 2).fixedSize(horizontal: false, vertical: true)
            }
            // The words take the room before the gap, so they stay on one line next to the control.
            .layoutPriority(1)
            Spacer(minLength: Space.xs)
            control().fixedSize()
        }
    }

    /// A state's dot (green set up, orange needs action, grey otherwise) and its word.
    private func statusLabel(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
    }

    /// A state's dot and a borderless menu, with the word as its label, of what the row can do. The dot is outside the
    /// menu, as a borderless menu drops shapes from its label. The menu shows the grey hover fill, like the rows.
    private func statusMenu(_ id: String, _ text: String, _ color: Color, @ViewBuilder _ items: () -> some View) -> some View {
        HStack(spacing: 2) {
            Circle().fill(color).frame(width: 7, height: 7)
            Menu(content: items) { Text(text) }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("\(id): \(text)")
                .padding(.horizontal, 4).padding(.vertical, 2)
                .hoverFill(state.hoveredButton == id)
                .onHover { if $0 { state.hoveredButton = id } else if state.hoveredButton == id { state.hoveredButton = nil } }
        }
        // The menu has an empty edge: its arrow ends on the edge of the controls, and the hover fill goes past it.
        .padding(.trailing, -10)
    }

    /// A logo in a 28 pt tile with a hairline.
    private func logoTile(_ logo: some View) -> some View {
        logo.frame(width: 18, height: 18)
            .frame(width: 28, height: 28)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator, lineWidth: 0.5))
    }

    /// Asks for the Linear key (spec 5.4); Return saves.
    private var linearSheet: some View {
        let store = TicketStore.shared
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                logoTile(serviceLogo("linear", Self.linearColor))
                Text("Connect Linear").font(.headline)
            }
            Text("Make a personal API key in Linear: Settings, Account, Security and access. Read permission is enough. The key stays in your Keychain.")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("Linear API key", text: $state.linearKey, prompt: Text("Paste the API key"))
                .labelsHidden().disabled(store.linearKeyBusy)
            if let error = store.linearPermissionError ?? store.linearKeychainError?.rawValue { NoteLine(error, .failed) }
            HStack {
                Spacer()
                Button("Cancel") { state.linearSheet = false }
                    .disabled(store.linearKeyBusy)
                Button("Save Key", action: saveLinearKey)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.linearKeyBusy || state.linearKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .interactiveDismissDisabled(store.linearKeyBusy)
        .padding(20)
        .frame(width: 460)
    }

    /// Asks for the values of a channel (spec 5.4), from its fields; Return saves. Fields start empty.
    private func pushSheet(_ channel: PushChannel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                logoTile(serviceLogo(channel.rawValue, Self.color(channel.color)))
                Text("Connect \(channel.title)").font(.headline)
            }
            Text(channel.hint).font(.callout).foregroundStyle(.secondary)
            Form {
                ForEach(channel.fields, id: \.key) { field in
                    let value = Binding(get: { state.pushValues[field.key, default: ""] }, set: {
                        state.pushValues[field.key] = $0
                        state.pushError = nil
                    })
                    if field.isSecret {
                        SecureField(field.label, text: value, prompt: Text(field.placeholder))
                    } else {
                        TextField(field.label, text: value, prompt: Text(field.placeholder))
                    }
                }
            }
            .formStyle(.columns)
            .disabled(state.pushChecking)
            if let error = state.pushError {
                NoteLine(error, .failed)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    state.pushChecking = false
                    state.pushSheet = nil
                }
                Button {
                    let values = state.pushValues
                    state.pushChecking = true
                    Task {
                        let failure = await push.verify(channel, values: values)
                        // Cancel, or a closed sheet, drops the result.
                        guard state.pushChecking, state.pushSheet == channel else { return }
                        state.pushChecking = false
                        if let failure {
                            state.pushError = failure
                        } else if push.save(channel, values: values) {
                            state.pushSheet = nil
                        } else {
                            state.pushError = "Could not update organization permissions. Open Organizations to resolve the error."
                        }
                    }
                } label: {
                    if state.pushChecking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Text("Save")
                    }
                }
                .keyboardShortcut(.defaultAction)
                // A field with a default value may stay empty.
                .disabled(state.pushChecking || channel.fields.contains { $0.defaultValue == nil && (state.pushValues[$0.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// A service's one-colour logo (simple-icons, CC0), drawn in its brand colour.
    private func serviceLogo(_ name: String, _ color: Color) -> some View {
        IconCache.image("\(name).svg") { Bundle.main.url(forResource: name, withExtension: "svg") }
            .map { Image(nsImage: $0).renderingMode(.template).resizable().aspectRatio(contentMode: .fit).foregroundStyle(color) }
    }

    private static let linearColor = color(0x5E6AD2)

    private static func color(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
    /// GitHub's black (#181717); white in dark mode, where the black does not show on the tile.
    private static let githubColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : NSColor(srgbRed: 0x18 / 255, green: 0x17 / 255, blue: 0x17 / 255, alpha: 1)
    })

    private func saveLinearKey() {
        let state = state
        TicketStore.shared.setLinearKey(state.linearKey) {
            state.linearKey = ""
            state.linearSheet = false
        }
    }

    /// Keys of the session window (PanelController.handle and the row menu); keep in step with spec 5.2. Each key in
    /// brackets shows as its own keycap; a space between keycaps parts two shortcuts.
    private static let cheatsheet: [(action: String, keys: String)] = [
        ("Open the session", "[Return]"),
        ("Select the next or previous row", "[↑] [↓]"),
        ("Mark as Done", "[⌘][D]"),
        ("Star or Unstar", "[⌘][S]"),
        ("Why This State", "[⌘][I]"),
        ("Hide or Unhide", "[⌘][⌫]"),
        ("Undo or Redo", "[⌘][Z] [⇧][⌘][Z]"),
        ("Show a tile, All to Aged", "[⌘][1] to [⌘][5]"),
        ("Clear the search, then close", "[Esc]"),
        ("More actions", "Right-click a row"),
        ("Move the pill along the edge", "[⌘] and drag"),
    ]

    /// "[⌘][1] to [⌘][5]": each bracketed key in a small keycap with a hairline, the words between as text, and a
    /// wider gap for a space between keycaps.
    private func keycaps(_ spec: String) -> some View {
        var pieces: [(text: String, key: Bool)] = []
        for (i, chunk) in spec.split(separator: "[", omittingEmptySubsequences: false).enumerated() {
            let parts = chunk.split(separator: "]", maxSplits: 1, omittingEmptySubsequences: false)
            if i > 0 { pieces.append((String(parts[0]), true)) }
            let text = (i > 0 ? parts.dropFirst().first : parts.first).map(String.init) ?? ""
            if !text.isEmpty { pieces.append((text.trimmingCharacters(in: .whitespaces), false)) }
        }
        return HStack(spacing: 4) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                if piece.key {
                    Text(piece.text).font(.system(size: 11))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .frame(minWidth: 20)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator, lineWidth: 0.5))
                } else if piece.text.isEmpty {
                    Color.clear.frame(width: 4, height: 1)
                } else {
                    Text(piece.text).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Section footer: an error in red when there is one, else a note.
    @ViewBuilder
    private func footer(_ error: String?, help: String? = nil) -> some View {
        if let error {
            NoteLine(error, .failed)
        } else if let help {
            NoteLine(help)
        }
    }

    /// Shows every entry before anything is written (spec 2.4, 2.6).
    private func installSheet(_ target: HookTarget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch target {
            case .claude:
                Text("Install Claude Code hooks").font(.headline)
                Text("Rounds adds these entries to ~/.claude/settings.json. Each runs \(model.helperPath) with \"async\": true, so no session waits for it.")
                    .font(.caption)
            case .codex:
                Text("Install Codex hooks").font(.headline)
                Text("Rounds adds these entries to ~/.codex/hooks.json. Each runs \(model.helperPath) with a 10-second timeout; it ends in a few milliseconds.")
                    .font(.caption)
            case .pi:
                Text("Install the pi extension").font(.headline)
                Text("Rounds copies rounds.ts to ~/.pi/agent/extensions. On these pi events it writes the session's state, process and session file to ~/Library/Application Support/Rounds/pi; no prompt or model text.")
                    .font(.caption)
            }
            ForEach(target.entries, id: \.event) { entry in
                Text("\(entry.event)\(entry.matcher.map { "  matcher: \($0)" } ?? "")").font(.system(.caption, design: .monospaced))
            }
            switch target {
            case .claude:
                Text("settings.json is written again with new formatting; a backup is kept at settings.json.rounds-backup.")
                    .font(.caption).foregroundStyle(.secondary)
            case .codex:
                Text("It also sets hooks = true under [features] in ~/.codex/config.toml. Each changed file keeps a backup next to it (.rounds-backup). Codex then asks you to review the new hooks before they run.")
                    .font(.caption).foregroundStyle(.secondary)
            case .pi:
                Text("No other file changes. pi loads the extension when a session starts; restart running sessions to see their state.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { state.installTarget = nil }
                Button("Install") {
                    run { try model.installHooks(target) }
                    state.installTarget = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            state.error = nil
        } catch {
            state.error = "\(error)"
        }
        model.refreshHookStatus()
    }
}

/// Demo mode neither reads nor saves the window frame, and each run has the same size, so its pictures compare.
private struct DemoWindow: NSViewRepresentable {
    final class View: NSView {
        override func viewDidMoveToWindow() {
            guard let window else { return }
            window.setFrameAutosaveName("")
            window.isRestorable = false
            // SwiftUI places the window after this call.
            DispatchQueue.main.async {
                // `drawPages` sets the size, and this can run after it.
                if Demo.pages != nil { return window.orderOut(nil) }
                window.setContentSize(Demo.windowSize)
                window.center()
            }
        }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ nsView: View, context: Context) {}
}
