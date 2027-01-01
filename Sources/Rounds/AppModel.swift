import AppKit
import AutoGit
import AutoGitCore
import Observation
import RoundsCore
import RoundsUI
import os

let log = Logger(subsystem: "com.henryqw.rounds", category: "app")
/// Each size change of the session window and its cause, at debug level, for `scripts/watch-frames.sh`.
let frameLog = Logger(subsystem: "com.henryqw.rounds", category: "frame")

/// What the last open of an Orca chat says: that it failed, or that the chat is on another Mac.
struct OpenNotice: Equatable {
    let text: String
    let kind: NoteLine.Kind
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var query = "" { didSet { regroup() } }
    /// The panel's Older filter: older rows join the panel's groups without a search.
    var includeOlder = false { didSet { if includeOlder != oldValue { regroup() } } }
    /// A wait the user opened since it began stops the pill's ringing, and a result the user opened leaves Last Call
    /// (Settings > Pill); off, no session counts as opened.
    var seenStopsAlert = appDefaults.object(forKey: "seenStopsAlert") as? Bool ?? true {
        didSet {
            appDefaults.set(seenStopsAlert, forKey: "seenStopsAlert")
            regroup()
        }
    }
    /// Settings > Filters: what Last Call counts and when a session is Older (spec 3.2).
    var lastCall = AppModel.loadLastCall() {
        didSet {
            guard lastCall != oldValue else { return }
            appDefaults.set(lastCall.subAgents, forKey: "countSubAgents")
            appDefaults.set(lastCall.agedHours, forKey: "agedHours")
            regroup()
        }
    }
    /// The panel's groups (follow the search).
    private(set) var groups = GroupedSessions()
    /// All groups without the search: the filter counts.
    private(set) var allGroups = GroupedSessions()
    /// The pill's counts of sessions (children too), from `allGroups`; set only when they change, so other row changes
    /// do not redraw the pill. `yourTurnCount` is the Last Call count, the number on the pill.
    private(set) var yourTurnCount = 0
    /// The waits among them (Needs input, Failed): the pill is orange while one waits, else green for the results.
    private(set) var waitCount = 0
    /// The Failed ones: the pill is red with a broken glass.
    private(set) var failedCount = 0
    /// The waits the user has not opened since they began: only these make the pill ring (grow and peek).
    private(set) var unseenWaitCount = 0
    private(set) var runningCount = 0
    var ringing: Bool { unseenWaitCount > 0 }
    /// The user's pull requests that need the user, from House Rules (spec 8): rows of Last Call under the sessions. Each is
    /// a wait: the pill counts it and is orange for it.
    private(set) var pullRequests: [PRRow] = []
    /// The event notices of House Rules with no more tries (EVT-7): rows of Last Call, and failures that make the pill red.
    private(set) var failedNotices: [EventNotice] = []
    /// The pull requests the user opened from Last Call, each with the reasons it had then, so a new reason rings again.
    @ObservationIgnored private var seenPullRequests = SeenPullRequests(appDefaults.dictionary(forKey: AppModel.seenPullRequestsKey) as? [String: [String]] ?? [:])
    private static let seenPullRequestsKey = "seenPullRequests"
    private(set) var marks = AppModel.loadMarks()
    private(set) var banner: String?
    /// Why the last open of an Orca chat failed, until the next open or until the session window or History closes.
    var openNotice: OpenNotice?
    private(set) var hookStatus: HookInstallStatus = .missing
    private(set) var hookError: String?

    let helperPath = Bundle.main.bundleURL.appending(path: "Contents/Helpers/rounds-hook").path
    private let home: URL
    private let sessionsRoot: URL
    private var projectsRoot: URL { home.appending(path: ".claude/projects") }
    private let stateDir: URL
    /// False until the first read of the session files ends: the rows are not known yet.
    private(set) var loaded = true
    /// Session folders available for the organization settings, including individual worktrees. No data of an Orca chat
    /// leaves the Mac, so its folder needs no rule.
    var organizationDirectories: [String] {
        Set((claudeSnapshot.rows + codexSnapshot.rows + piSnapshot.rows + herdrSnapshot.rows).map(\.cwd).filter { $0.hasPrefix("/") }).sorted()
    }
    private(set) var claudeSnapshot = SessionSnapshot()
    /// The sessions of the last read. A hook event changes only their state, so it reads no session file.
    @ObservationIgnored private var claudeSessions: [DesktopSession] = []
    /// The last hook event of each session or thread, by id; read again when the state folder changes.
    @ObservationIgnored private var states: [String: HookState] = [:]
    /// Codex threads (spec 2.6), from Codex's database; state from hooks and the rollout tail.
    private(set) var codexSnapshot = SessionSnapshot()
    /// Tests replace it.
    @ObservationIgnored var isCodexRunning = { Processes.isRunning("codex") }
    /// The threads Codex lists; nil when Codex is not installed or its database did not load.
    @ObservationIgnored private var codexThreads: [CodexThread]?
    /// Modification dates and sizes of the database and its write-ahead log when `codexThreads` was read.
    @ObservationIgnored private var codexStamp: [Double] = []
    @ObservationIgnored private var hookStamp: [Double] = []
    private(set) var codexInstalled = false
    private(set) var codexHookStatus: HookInstallStatus = .missing
    private(set) var codexError: String?
    private(set) var codexHookError: String?
    var codexHome: URL { home.appending(path: ".codex") }
    @ObservationIgnored private let turnCache = FileCache<CodexTurn?>()
    private let piSource: PiSource
    private(set) var piSnapshot = SessionSnapshot()
    private(set) var piInstalled = false
    private(set) var piExtensionStatus: HookInstallStatus = .missing
    private var piExtension: URL { piSource.extensionFile }
    /// herdr agents (spec 2.5), kept apart because they update from the socket, not from files.
    private(set) var herdrSnapshot = SessionSnapshot()
    private(set) var herdrConnection: HerdrMonitor.Status = .notRunning
    /// Agent id to its last status and when that status began (herdr reports no times).
    @ObservationIgnored private var herdrSince: [String: (status: String, since: Date)] = [:]
    /// Takes the rows of herdr and Orca that waited before Rounds started, as both answer after the first check. Tests
    /// replace it.
    @ObservationIgnored var learnRows: ([SessionRow]) -> Void = { PushStore.shared.learn($0) }
    @ObservationIgnored private var herdrAnswered = false
    @ObservationIgnored private let startedAt = Date()
    /// Takes the waits that show under another row id from now on. Tests replace it.
    @ObservationIgnored lazy var moveWaits: ([(from: String, to: SessionRow)]) -> Void = { [unowned self] in
        PushStore.shared.move($0)
        history.move($0)
    }
    @ObservationIgnored private(set) lazy var history = HistoryStore.shared
    @ObservationIgnored private var herdrAgents: [HerdrAgent] = []
    @ObservationIgnored private var herdr: HerdrMonitor?
    /// Settings > Sources: Orca bot chats are a source (spec 2.5.1); off until the user turns it on.
    var orcaOn = appDefaults.bool(forKey: "orcaChats") {
        didSet {
            guard orcaOn != oldValue else { return }
            if usesStores { appDefaults.set(orcaOn, forKey: "orcaChats") }
            followOrcaSwitch()
        }
    }
    private(set) var orcaStatus = OrcaMonitor.Status.checking
    /// A line for each other Mac whose bots Rounds cannot read now.
    private(set) var orcaAway: [String] = []
    private var orcaSnapshot = SessionSnapshot()
    @ObservationIgnored private var orca: OrcaMonitor?
    /// The Orca chat that opens now, and the number of the last open: an open that is no longer the last one does nothing more.
    @ObservationIgnored private var opening: String?
    @ObservationIgnored private var opens = 0
    /// Opens a chat in Orca, true once Orca confirms it. Tests replace it.
    @ObservationIgnored var openInOrca: (OrcaChat) async -> Bool = { _ in false }
    /// Brings Orca of this Mac to the front. Tests replace it.
    @ObservationIgnored var showOrca: () -> Void = {}
    @ObservationIgnored private var roots: [String: String] = [:]
    private var lastFailures: Set<URL> = []
    @ObservationIgnored private let tailCache = FileCache<LastMessage>()
    /// The tails of sessions with an open question: read further back, and only an answer ends the question.
    @ObservationIgnored private let questionCache = FileCache<LastMessage>()
    /// The start of the last question whose end Rounds saw in the transcript, by CLI session id. The turn can go on until
    /// the question and its answer are too far back to read. A session with no hook state has no entry.
    @ObservationIgnored private var endedQuestions: [String: Date] = [:]
    @ObservationIgnored private var sessionCache = FileCache<Result<DesktopSession, DesktopSessionError>>()
    @ObservationIgnored private let stateCache = FileCache<HookState?>()
    @ObservationIgnored private var watchers: [DirectoryWatcher] = []
    /// Nil while the session folder does not exist: a watcher on a missing folder never reports.
    @ObservationIgnored private var sessionsWatcher: DirectoryWatcher?
    @ObservationIgnored private var timer: Timer?

    /// Off in tests: no store reads or writes the user's data.
    @ObservationIgnored private var usesStores = true
    /// For tests: takes the rows of each regroup in place of the stores.
    @ObservationIgnored var checkRows: ([SessionRow]) -> Void = { _ in }

    /// For tests: every source is off, and nothing is read, watched or saved.
    init(banner: String?) {
        (home, sessionsRoot, stateDir, piSource) = (.homeDirectory, .applicationSupportDirectory, hookStateDirectory(), PiSource())
        (self.banner, usesStores, marks) = (banner, false, SessionMarks())
    }

    /// For tests: reads and watches the session files in `home`, and no herdr, Orca or store.
    init(home: URL, isPi: @escaping (Int32) -> Bool = Processes.isPi) {
        (self.home, sessionsRoot, stateDir) = (home, home.appending(path: "sessions"), home.appending(path: "state"))
        piSource = PiSource(home: home.appending(path: ".pi/agent"), stateDirectory: home.appending(path: "pi-state"), isRunning: isPi)
        (usesStores, marks) = (false, SessionMarks())
        history = HistoryStore(directory: home.appending(path: "history"))
        load {}
    }

    private init() {
        (home, stateDir, piSource) = (.homeDirectory, hookStateDirectory(), PiSource())
        sessionsRoot = URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions")
        TicketStore.shared.onChange = { [weak self] in self?.regroup() }
        // Demo mode: fixed rows, every source on, and no watcher, timer or herdr connection.
        if Demo.isOn {
            (hookStatus, codexInstalled, codexHookStatus, herdrConnection) = (.installed, true, .installed, .connected(Demo.rows().herdr.count))
            (piInstalled, piExtensionStatus) = (true, .installed)
            (orcaOn, orcaStatus) = (true, .connected(Demo.rows().orca.count { $0.parentId == nil }))
            setDemoRows(Demo.rows())
            return
        }
        load { [self] in follow() }
    }

    /// The first read, off the main thread, as the session files can be hundreds of MB. Until it ends, only it has the
    /// file caches, and no watcher runs.
    private func load(then: @escaping @MainActor () -> Void) {
        loaded = false
        codexInstalled = FileManager.default.fileExists(atPath: codexHome.path)
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        piSource.prepareStateDirectory()
        Task {
            let files = await Self.readSessionFiles(claude: sessionsRoot, pi: piSource.sessionDirectory)
            (sessionCache, piSource.sessionCache) = (files.claude, files.pi)
            start()
            then()
        }
    }

    private struct SessionFiles {
        let claude = FileCache<Result<DesktopSession, DesktopSessionError>>(), pi = FileCache<PiSession?>()
    }

    @concurrent private nonisolated static func readSessionFiles(claude: URL, pi: URL) async -> sending SessionFiles {
        let files = SessionFiles()
        _ = loadDesktopSessions(root: claude, cache: files.claude)
        for url in PiSource.sessionFiles(in: pi) { _ = PiSource.session(at: url, cache: files.pi) }
        return files
    }

    /// Watches, then reads: a file that changed during the first read has a new date or size, so it is read again here, and a
    /// later change sends an event.
    private func start() {
        loaded = true
        // Each watcher reads only its own source.
        watchers = [
            DirectoryWatcher(paths: [stateDir.path]) { [weak self] paths in MainActor.assumeIsolated { self?.hookStatesChanged(paths) } },
            // Rollout files change on every Codex event; a longer latency keeps the reads rare.
            DirectoryWatcher(paths: [codexHome.appending(path: "sessions").path], latency: 1) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(claude: false, pi: false) } },
            // pi writes its session file on every message, as Codex does its rollout.
            DirectoryWatcher(paths: piSource.watchPaths, latency: 1) { [weak self] paths in
                MainActor.assumeIsolated {
                    self?.refreshPi(changed: paths)
                    self?.regroup()
                }
            },
        ]
        refreshAll()
        piSource.pruneStates()
        // Delete state of archived or unknown sessions only when both session lists loaded without failures.
        let reliable = !claudeSnapshot.rows.isEmpty && lastFailures.isEmpty && (!codexInstalled || codexThreads != nil)
        let claudeIds = claudeSnapshot.rows.compactMap(\.session).filter { !$0.isArchived }.compactMap(\.cliSessionId)
        pruneStateFiles(dir: stateDir, liveIds: reliable ? Set(claudeIds).union(codexThreads?.map(\.id) ?? []) : nil)
    }

    /// The sources that are no files, and the 30 s timer.
    private func follow() {
        herdr = HerdrMonitor { [weak self] agents, status in self?.updateHerdr(agents, status) }
        connect(OrcaMonitor { [weak self] in self?.updateOrca($0) })
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAll()
                self?.herdr?.refresh()
            }
        }
        timer?.tolerance = 5
        // Also while an alert is open.
        timer.map { RunLoop.main.add($0, forMode: .common) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(pi: false) } }
        }
    }

    /// Hook states, every source and the hook install status: at launch and every 30 s (for the time windows).
    private func refreshAll() {
        readHookStates()
        refreshClaude()
        refreshCodex()
        refreshPi()
        // Before the only regroup: the first check learns the rows of the sources that are on (2.9).
        readHookStatus(force: false)
        regroup()
    }

    /// Reads the sources again, then regroups.
    private func refresh(claude: Bool = true, codex: Bool = true, pi: Bool = true) {
        if claude { refreshClaude() }
        if codex { refreshCodex() }
        if pi { refreshPi() }
        regroup()
    }

    /// A state file names its session or thread; a file of neither (a new session) refreshes both sources. The session file
    /// of a new Claude session has its own event, once its folder is watched.
    func hookStatesChanged(_ paths: [String]) {
        readHookStates()
        let ids = Set(paths.map { URL(fileURLWithPath: $0).lastPathComponent })
        let claudeIds = Set(claudeSnapshot.rows.compactMap(\.session?.cliSessionId))
        if !ids.isSubset(of: codexThreads?.map(\.id) ?? []) { sessionsWatcher == nil ? refreshClaude() : classifyClaude() }
        if !ids.isSubset(of: claudeIds) { refreshCodex() }
        regroup()
    }

    /// Shortens large state files, then reads the last hook event of each session.
    private func readHookStates() {
        pruneStateFiles(dir: stateDir, liveIds: nil)
        states = loadHookStates(dir: stateDir, cache: stateCache)
        endedQuestions = endedQuestions.filter { states[$0.key] != nil }
    }

    private func refreshClaude() {
        guard FileManager.default.fileExists(atPath: sessionsRoot.path) else {
            banner = "Claude desktop session data not found at \(sessionsRoot.path)"
            (claudeSessions, claudeSnapshot, sessionsWatcher) = ([], SessionSnapshot(), nil)
            return
        }
        if sessionsWatcher == nil {
            sessionsWatcher = DirectoryWatcher(paths: [sessionsRoot.path]) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(codex: false, pi: false) } }
        }
        let (sessions, failures) = loadDesktopSessions(root: sessionsRoot, cache: sessionCache)
        let failed = Set(failures.map(\.url))
        // A failure that survives a second read is real; a single one can be a write in progress.
        let persistent = failed.intersection(lastFailures)
        for f in failures where persistent.contains(f.url) { log.error("unreadable session \(f.url.path, privacy: .public): \(String(describing: f.error), privacy: .public)") }
        lastFailures = failed
        banner = persistent.isEmpty ? nil : "\(persistent.count) sessions unreadable: Claude desktop format may have changed"
        claudeSessions = sessions
        classifyClaude()
    }

    private func classifyClaude() {
        let claude = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first
        let now = Date()
        claudeSnapshot = SessionSnapshot(claudeSessions) { s in
            let hook = s.cliSessionId.flatMap { states[$0] }
            // A wrap-up without `needsUser` can still have asked a question; only the transcript holds it.
            let wrapUpQuestion = s.hasWrapUp && s.wrapUpNeedsUser == nil
            let tail = !s.isArchived && (needsTail(session: s, hook: hook) || wrapUpQuestion) ? cachedTail(s, question: hook.flatMap { $0.hasOpenQuestion ? $0.last.at : nil }) : nil
            let input = ClassifierInput(session: s, hook: hook, tail: tail, claudeRunning: claude != nil, claudeLaunchedAt: claude?.launchDate, now: now)
            var row = SessionRow(session: s, status: classify(input))
            // A Barback works only while its Bartender works (spec 5.2).
            if row.bouncerId != nil, row.status.state.group == .running, let id = s.cliSessionId,
               let url = transcriptURL(cwd: s.cwd, cliSessionId: id, projectsRoot: projectsRoot) {
                row.barbacks = liveSubagents(transcript: url, now: now)
            }
            return (row, .claude(input))
        }
    }

    /// `question`: when the open question or plan of the hooks began.
    private func cachedTail(_ s: DesktopSession, question: Date?) -> LastMessage? {
        guard let id = s.cliSessionId, let url = transcriptURL(cwd: s.cwd, cliSessionId: id, projectsRoot: projectsRoot) else { return nil }
        guard let question else { return tailCache.value(at: url, read: { readTail($0) }) { LastMessage.parse($0) } }
        let tail = questionCache.value(at: url, read: readQuestionTail) { LastMessage.parse($0, openQuestion: true) }
        switch tail {
        case .unknown: return endedQuestions[id] == question ? .inProgress : tail
        // Also after an end: the hook event can come before the question is in the transcript.
        case .waiting: endedQuestions[id] = nil
        case .inProgress, .endTurn, .question, .interrupted: endedQuestions[id] = question
        case nil: break
        }
        return tail
    }

    private func refreshCodex() {
        codexInstalled = FileManager.default.fileExists(atPath: codexHome.path)
        guard codexInstalled else {
            (codexSnapshot, codexThreads, codexError) = (SessionSnapshot(), nil, nil)
            return
        }
        do {
            // The thread query runs again only when the database or its write-ahead log changed.
            let database = codexHome.appending(path: "state_5.sqlite")
            let stamp = Self.stamp([database, codexHome.appending(path: "state_5.sqlite-wal")])
            let threads = try codexThreads.flatMap { stamp == codexStamp ? $0 : nil } ?? loadCodexThreads(database: database)
            (codexThreads, codexStamp) = (threads, stamp)
            let live = isCodexRunning()
            let now = Date()
            codexSnapshot = SessionSnapshot(threads) { t in
                // A thread quiet for the Aged time is Older whatever its rollout says; skip reading the file.
                let rollout = URL(fileURLWithPath: t.rolloutPath)
                let hook = states[t.id]
                let aged = t.isAged(hook: hook, now: now, after: lastCall.agedAfter)
                let turn = aged ? nil : turnCache.value(at: rollout, read: readCodexRolloutTail, decode: parseCodexRollout) ?? nil
                let status = classifyCodex(t, hook: hook, turn: turn, live: live, aged: aged)
                return (SessionRow(thread: t, status: status), .codex(t, hook: hook, turn: turn, live: live, aged: aged))
            }
            codexError = nil
        } catch {
            if codexError == nil { log.error("Codex threads unreadable: \(String(describing: error), privacy: .public)") }
            (codexSnapshot, codexThreads) = (SessionSnapshot(), nil)
            codexError = "Codex threads are unreadable (\(error)); the Codex format may have changed."
        }
    }

    private func refreshPi(changed: [String]? = nil) {
        let previousPanes = piSource.paneSessions
        let snapshot = piSource.refresh(changed: changed, agedAfter: lastCall.agedAfter)
        piSnapshot = snapshot ?? SessionSnapshot()
        piInstalled = snapshot != nil
        if piSource.paneSessions != previousPanes { updateHerdrRows() }
    }

    /// Hook install status: at launch, when Settings opens or changes the hooks, and every 30 s when one of its files
    /// changed. A change turns a source on or off, so the caller groups the rows again.
    func refreshHookStatus() {
        guard !Demo.isOn else { return }
        readHookStatus(force: true)
        regroup()
    }

    private func readHookStatus(force: Bool) {
        let stamp = Self.stamp([installer(.claude).settingsURL, installer(.codex).settingsURL, codexHome.appending(path: "config.toml"), piExtension])
        guard force || stamp != hookStamp else { return }
        hookStamp = stamp
        do {
            hookStatus = try installer(.claude).status(helperPath: helperPath)
            hookError = nil
        } catch {
            hookError = "settings.json is not valid JSON: \(error)"
        }
        // The pi extension is installed when the file is the one this app ships; another copy needs an update.
        let installedExtension = try? Data(contentsOf: piExtension)
        piExtensionStatus = installedExtension.map { $0 == bundledPiExtension ? .installed : .wrongPath(found: piExtension.path) } ?? .missing
        guard codexInstalled else {
            codexHookError = nil
            return
        }
        do {
            let status = try installer(.codex).status(helperPath: helperPath)
            let enabled = (try? String(contentsOf: codexHome.appending(path: "config.toml"), encoding: .utf8)).map(CodexConfig.hooksEnabled) ?? false
            codexHookStatus = status == .installed && !enabled ? .missing : status
            codexHookError = nil
        } catch {
            codexHookError = "hooks.json is not valid JSON: \(error)"
        }
    }

    /// The modification date and size of each file (zeros for a missing file): a cheap test for a change.
    private static func stamp(_ urls: [URL]) -> [Double] {
        urls.flatMap { url in
            let values = try? url.resourceValues(forKeys: Set(fileCacheKeys))
            return [values?.contentModificationDate?.timeIntervalSince1970 ?? 0, Double(values?.fileSize ?? 0)]
        }
    }

    private func installer(_ target: HookTarget) -> HookInstaller {
        switch target {
        case .claude: HookInstaller(settingsURL: home.appending(path: ".claude/settings.json"))
        case .codex: HookInstaller(settingsURL: codexHome.appending(path: "hooks.json"), target: .codex)
        case .pi: fatalError("pi has an extension file, not a hooks file")
        }
    }

    /// `Resources/rounds-pi.ts` in the app bundle.
    private var bundledPiExtension: Data? {
        Bundle.main.url(forResource: "rounds-pi.ts", withExtension: nil).flatMap { try? Data(contentsOf: $0) }
    }

    func hookStatus(_ target: HookTarget) -> HookInstallStatus {
        switch target {
        case .claude: hookStatus
        case .codex: codexHookStatus
        case .pi: piExtensionStatus
        }
    }

    /// A source is on while it can report live state (spec 2): Claude and Codex with hooks (a wrong helper path still
    /// counts, as the old helper runs until Repair Hooks), pi with its extension (an older copy still counts), herdr
    /// while connected. The window shows only sources that are on.
    var claudeOn: Bool { hookStatus != .missing }
    var codexOn: Bool { codexInstalled && codexHookStatus != .missing }
    var herdrOn: Bool { if case .connected = herdrConnection { true } else { false } }
    var piOn: Bool { piInstalled && piExtensionStatus != .missing }

    /// The apps "Another Round?" can start a session in: the sources that are on.
    var newSessionApps: [NewSessionApp] { [claudeOn ? .claude : nil, codexOn ? .codex : nil, herdrOn ? .herdr : nil].compactMap { $0 } }

    /// A new Claude Code session (`claude://code/new`); Codex has no link for a new thread, so its app opens; herdr
    /// comes to the front, where the user starts an agent.
    func startNewSession(_ app: NewSessionApp) {
        switch app {
        case .claude: NSWorkspace.shared.open(URL(string: "claude://code/new")!)
        case .codex: NSWorkspace.shared.open(URL(string: "codex://")!)
        case .herdr: herdr?.show()
        }
    }

    /// Writes the Rounds entries; for Codex it also turns on `[features] hooks` in `~/.codex/config.toml`.
    /// pi: copies the extension to `~/.pi/agent/extensions/rounds.ts`; a pi that runs loads it at its next start.
    func installHooks(_ target: HookTarget) throws {
        if target == .pi {
            guard let data = bundledPiExtension else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(at: piExtension.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try data.write(to: piExtension, options: .atomic)
        }
        try installer(target).install(helperPath: helperPath)
        if target == .codex { try CodexConfig.enableHooks(at: codexHome.appending(path: "config.toml")) }
    }

    func removeHooks(_ target: HookTarget) throws {
        if target == .pi { return try FileManager.default.removeItem(at: piExtension) }
        try installer(target).remove()
    }

    func updateHerdr(_ agents: [HerdrAgent], _ status: HerdrMonitor.Status) {
        let wasOn = herdrOn, before = herdrSnapshot.rows
        herdrConnection = status
        herdrAgents = agents
        updateHerdrRows()
        if herdrOn, !herdrAnswered {
            herdrAnswered = true
            learnRows(herdrSnapshot.rows)
        }
        // After the learn: a pi wait that still waits to go out is not from before Rounds.
        if herdrOn != wasOn, piOn {
            moveWaits(movedWaits(herdr: wasOn ? before : herdrSnapshot.rows, toHerdr: herdrOn))
        }
        regroup()
    }

    /// The pi waits in herdr panes: such a session shows as the herdr agent, and as itself while herdr does not answer.
    private func movedWaits(herdr: [SessionRow], toHerdr: Bool) -> [(from: String, to: SessionRow)] {
        let agents = Dictionary(herdr.map { ($0.id, $0) }) { $1 }
        return piSnapshot.rows.compactMap { pi in
            guard case .pi(let session) = pi.source, let agent = agents["herdr:" + session.path],
                  pi.status.state.waits, agent.status.state == pi.status.state else { return nil }
            return toHerdr ? (pi.id, agent) : (agent.id, pi)
        }
    }

    /// herdr rows from the last agent list, with the pi sessions herdr did not report joined to their panes.
    private func updateHerdrRows() {
        let now = Date()
        var since: [String: (status: String, since: Date)] = [:]
        let listed = joiningSessions(herdrAgents, paneSessions: piSource.paneSessions).filter(\.isListed)
        herdrSnapshot = SessionSnapshot(listed) { a in
            let start: Date
            if let previous = herdrSince[a.id] {
                start = herdrStateStart(previous: previous, status: a.agentStatus, now: now)
            } else {
                // First sight (launch or a new pane): the agent's session file shows its last activity. A quiet
                // agent without one has no known activity, so it counts as old; a busy one starts now.
                let modified = a.sessionPath.flatMap { try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
                start = modified ?? (a.agentStatus == "working" || a.agentStatus == "blocked" ? now : .distantPast)
            }
            since[a.id] = (a.agentStatus, start)
            let row = SessionRow(agent: a, status: herdrStatus(a.agentStatus, since: start))
            return (row, .herdr(status: a.agentStatus, since: start))
        }
        // A read that failed lists no agent: the start times stay, so the same waits do not begin again.
        if herdrOn { herdrSince = since }
    }

    func connect(_ monitor: OrcaMonitor) {
        orca = monitor
        (openInOrca, showOrca) = (monitor.open, monitor.show)
        if orcaOn { monitor.start() }
    }

    func updateOrca(_ report: OrcaMonitor.Report) {
        (orcaStatus, orcaAway) = (report.status, report.away)
        orcaSnapshot = SessionSnapshot(report.chats) { (SessionRow(orca: $0), .orca($0.signals)) }
        // By time, not by the first answer: the Items of each bot come in answers of their own.
        learnRows(orcaSnapshot.rows.filter { $0.status.since < startedAt })
        regroup()
    }

    /// Demo mode has no monitor: the switch only shows and hides the demo rows.
    private func followOrcaSwitch() {
        if let orca {
            orcaSnapshot = SessionSnapshot()
            (orcaStatus, orcaAway) = (.checking, [])
            if orcaOn { orca.start() } else { orca.stop() }
        }
        regroup()
    }

    /// The session window opened: the Orca chats are read now, not at the next poll.
    func refreshOrca() { orca?.refresh() }

    /// The project folder of a session folder (its git repository's main checkout), cached per folder.
    func root(for cwd: String) -> String {
        if let hit = roots[cwd] { return hit }
        let root = projectRoot(for: cwd)
        roots[cwd] = root
        return root
    }

    /// Claude sessions and Codex threads open through their app's link (spec 5.5), which also brings the app to the
    /// front; herdr agents are focused in herdr. False only for an Orca chat: not
    /// confirmed, already opening, canceled, or open on another Mac.
    func open(_ row: SessionRow) async -> Bool {
        if let chat = row.orcaChat { return await open(chat, of: row) }
        cancelOpen()
        updateMarks { $0.markSeen(row.openId, at: Date()) }
        switch row.source {
        case .claude:
            NSWorkspace.shared.open(URL(string: "claude://code/continue")!.appending(queryItems: [URLQueryItem(name: "session", value: row.openId)]))
        case .codex(let thread):
            if let url = URL(string: "codex://threads/\(thread.id)") { NSWorkspace.shared.open(url) }
        case .herdr(let agent): herdr?.focus(agent)
        case .pi(let session): openPi(session)
        case .orca: break
        }
        return true
    }

    /// The user closed the window or opened another row: a reply of Orca that comes later does nothing, and the last
    /// notice goes.
    func cancelOpen() {
        opens += 1
        (opening, openNotice) = (nil, nil)
    }

    /// A chat that did not open stays unseen. A second open of the same chat while one runs does nothing.
    private func open(_ chat: OrcaChat, of row: SessionRow) async -> Bool {
        guard opening != row.id else { return false }
        cancelOpen()
        opening = row.id
        let current = opens
        let opened = await openInOrca(chat)
        guard opens == current else { return false }
        opening = nil
        guard opened else {
            openNotice = OpenNotice(text: "Orca could not open this chat. Open Orca\(chat.server.map { " on " + $0.name } ?? "") and try again.", kind: .failed)
            return false
        }
        updateMarks { $0.markSeen(row.id, at: Date()) }
        if let server = chat.server {
            // Orca of this Mac would show another chat, and the user could answer in it.
            openNotice = OpenNotice(text: "Orca opened this chat on \(server.name), not on this Mac.", kind: .info)
            return false
        }
        showOrca()
        return true
    }

    /// A pi session (only a running one has a row): its terminal (in rootshell, its pane), or its herdr pane.
    private func openPi(_ session: PiSession) {
        guard let pid = piSource.pid(for: session) else { return }
        // A pi in a herdr pane runs under the herdr server, with no terminal app above it.
        if let client = TerminalOpener.client(above: pid) { TerminalOpener.show(client) }
        else if let pane = piSource.pane(for: pid) { herdr?.focus(pane: pane) }
    }

    /// Why This State… (spec 3.4): the classifier input of a row and what the classifier says about it, with whether the
    /// user has seen the state and why the row shows another state. Nil for a row with no input (some demo rows).
    func explain(_ row: SessionRow) -> (input: StateInput, status: SessionStatus, explanation: StateExplanation)? {
        let snapshot = switch row.source {
        case .claude: claudeSnapshot
        case .codex: codexSnapshot
        case .pi: piSnapshot
        case .herdr: herdrSnapshot
        case .orca: orcaSnapshot
        }
        guard let input = snapshot.input(for: row) else { return nil }
        let (status, explanation) = input.explain(row)
        return (input, status, explanation)
    }

    /// Report Wrong State… (spec 2.10): saves the report in the reports folder and returns the file. `shown` is the
    /// classifier's state, so the report replays to it.
    func saveReport(input: StateInput, shown: SessionState, explanation: StateExplanation, correct: SessionState?) throws -> URL {
        try save(WrongStateReport(input: input, shown: shown, explanation: explanation, correct: correct, savedAt: Date()), in: reportsDirectory())
    }

    /// Demo mode only: new placeholder rows (`Demo`'s window-turn scene).
    /// The demo's quiet sessions are seen, so they show in Served and Last Call has only what wants the user.
    func setDemoRows(_ r: (claude: [SessionRow], codex: [SessionRow], herdr: [SessionRow], orca: [SessionRow])) {
        let now = Date()
        claudeSnapshot = SessionSnapshot(r.claude) { ($0, Demo.input(for: $0, now: now)) }
        codexSnapshot = SessionSnapshot(r.codex) { ($0, Demo.input(for: $0, now: now)) }
        herdrSnapshot = SessionSnapshot(r.herdr) { ($0, Demo.input(for: $0, now: now)) }
        orcaSnapshot = SessionSnapshot(r.orca) { ($0, Demo.input(for: $0, now: now)) }
        for row in r.claude + r.codex + r.herdr where row.status.state.group == .quiet { marks.markSeen(row.id, at: now) }
        regroup()
    }

    private func regroup() {
        guard loaded else { return }
        // A pi session that runs in herdr shows once, as the herdr agent, which can focus its pane.
        let inHerdr = Set(herdrSnapshot.rows.compactMap { if case .herdr(let a) = $0.source { a.sessionPath } else { nil } })
        let pi = piOn ? piSnapshot.rows.filter { if case .pi(let s) = $0.source { !inHerdr.contains(s.path) } else { true } }.map { $0.underHerdr(inHerdr) } : []
        let listed = (claudeOn ? claudeSnapshot.rows : []) + (codexOn ? codexSnapshot.rows : []) + pi + herdrSnapshot.rows + (orcaOn ? orcaSnapshot.rows : [])
        guard usesStores else { return checkRows(listed) }
        let tickets = TicketStore.shared
        tickets.piSessions = piSource.sessions
        let rows = listed.map { r in
            var r = r
            r.tickets = tickets.tickets(for: r)
            return r
        }
        let now = Date()
        allGroups = group(rows, query: "", marks: marks, trackSeen: seenStopsAlert, rule: lastCall, now: now)
        // Without a search or the Older filter the window shows the same groups as the pill.
        groups = query.isEmpty && !includeOlder ? allGroups
            : group(rows, query: query, marks: marks, includeOlder: includeOlder, trackSeen: seenStopsAlert, rule: lastCall, now: now)
        let sessions = allGroups.sessions
        PushStore.shared.check(sessions)
        history.check(sessions) { URL(fileURLWithPath: root(for: $0.cwd)).lastPathComponent }
        publishCounts()
        // Only the rows the window lists are looked up; the older, done and hidden ones only while the Aged filter or a
        // search shows them.
        var ids = Set(sessions.map(\.id))
        tickets.list(sessions + (includeOlder || !query.isEmpty ? groups.all.filter { ids.insert($0.id).inserted } : []))
        HoverCard.shared.keepFrames(of: groups.all)
    }

    private static func loadLastCall() -> LastCallRule {
        var rule = LastCallRule()
        rule.subAgents = appDefaults.object(forKey: "countSubAgents") as? Bool ?? rule.subAgents
        rule.agedHours = appDefaults.object(forKey: "agedHours") as? Int ?? rule.agedHours
        return rule
    }

    /// Mark All as Seen (the Last Call tile's menu): every unseen Last Call session is seen now, so a result leaves Last
    /// Call and a wait stops the pill's ringing.
    /// The pill shows the Last Call count: the sessions, and the pull requests that need the user. It rings only for a
    /// wait the user has not opened.
    private func publishCounts() {
        let g = allGroups, running = g.countedSessions.count { $0.countedGroup == .running }
        let prs = pullRequests.count + failedNotices.count, unseenPRs = pullRequests.count { !isSeen($0) }
        if yourTurnCount != g.lastCallCount + prs { yourTurnCount = g.lastCallCount + prs }
        if waitCount != g.waitCount + prs { waitCount = g.waitCount + prs }
        if failedCount != g.failedCount + failedNotices.count { failedCount = g.failedCount + failedNotices.count }
        if unseenWaitCount != g.unseenWaitCount + unseenPRs { unseenWaitCount = g.unseenWaitCount + unseenPRs }
        if runningCount != running { runningCount = running }
    }

    /// House Rules calls this when its pull requests that need the user can have changed (`AutoGitAttention.changed`).
    func pullRequestsChanged() {
        // Nil: House Rules is off, or the pull requests are not known now. The list is empty then, and the marks stay.
        let known = AutoGitAttention.pullRequests
        if let known {
            var seen = seenPullRequests
            seen.keep(known)
            saveSeenPullRequests(seen)
        }
        let rows = known ?? []
        if rows != pullRequests { pullRequests = rows }
        let notices = AutoGitAttention.failedNotices
        if notices != failedNotices { failedNotices = notices }
        publishCounts()
    }

    /// With "Stop the alert for opened sessions" off, nothing is seen, as for sessions.
    func isSeen(_ pr: PRRow) -> Bool { seenStopsAlert && seenPullRequests.contains(pr) }

    /// Opens the pull request on GitHub. It stays in Last Call while it needs the user, and the pill stops ringing for it.
    func open(_ pr: PRRow) {
        if let url = pr.url { NSWorkspace.shared.open(url) }
        markSeen([pr])
    }

    private func markSeen(_ prs: [PRRow]) {
        var seen = seenPullRequests
        seen.mark(prs)
        saveSeenPullRequests(seen)
        publishCounts()
    }

    private func saveSeenPullRequests(_ seen: SeenPullRequests) {
        guard seen != seenPullRequests else { return }
        seenPullRequests = seen
        appDefaults.set(seen.stored, forKey: Self.seenPullRequestsKey)
    }

    func markAllSeen() {
        markSeen(pullRequests)
        let now = Date()
        updateMarks { marks in
            for r in allGroups.sessions where r.status.group == .yourTurn && !r.isSeen { marks.markSeen(r.id, at: now) }
        }
    }

    // Local marks: Rounds only. Claude desktop has no safe way to archive a session from outside.
    func markDone(_ row: SessionRow) { updateMarks { $0.markDone(row.id, at: Date()) } }
    func hide(_ row: SessionRow) { updateMarks { $0.hide(row.id) } }
    func unhide(_ row: SessionRow) { updateMarks { $0.unhide(row.id) } }
    func isHidden(_ row: SessionRow) -> Bool { marks.hidden.contains(row.id) }
    func toggleStar(_ row: SessionRow) { updateMarks { $0.toggleStar(row.id) } }
    /// Puts back marks saved before a change (undo and redo).
    func restoreMarks(_ saved: SessionMarks) { updateMarks { $0 = saved } }

    private static let marksKey = "marks"

    private static func loadMarks() -> SessionMarks {
        appDefaults.data(forKey: marksKey).flatMap { try? JSONDecoder().decode(SessionMarks.self, from: $0) } ?? SessionMarks()
    }

    private func updateMarks(_ change: (inout SessionMarks) -> Void) {
        change(&marks)
        if usesStores { appDefaults.set(try? JSONEncoder().encode(marks), forKey: Self.marksKey) }
        regroup()
    }
}

enum NewSessionApp {
    case claude, codex, herdr

    /// The source whose icon the "Another round?" banner shows.
    var sourceName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .herdr: "herdr"
        }
    }

    /// The icon button's hint and VoiceOver label.
    var menuTitle: String {
        switch self {
        case .claude: "New Claude Code Session"
        case .codex: "Open Codex"
        case .herdr: "Open herdr"
        }
    }
}
