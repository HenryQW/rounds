import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

/// A home folder with session files, for `AppModel(home:)`.
@MainActor
private struct Home {
    let url: URL
    var states: URL { url.appending(path: "state") }

    init(in folder: URL = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()) {
        url = folder.appending(path: "rounds-app-test-\(UUID().uuidString)")
    }

    func write(_ path: String, _ data: Data) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    func claude(_ id: String, title: String = "Title") throws {
        try write("sessions/account/org/local_\(id).json", JSONSerialization.data(withJSONObject: [
            "sessionId": "local_\(id)", "cliSessionId": id, "cwd": "/project", "title": title, "isArchived": false,
            "lastActivityAt": Date().timeIntervalSince1970 * 1000,
        ]))
    }

    func hook(_ id: String, _ event: String) throws {
        try write("state/\(id)", Data(HookLine(at: Date(), event: event, detail: "Bash", backgroundTasks: nil, cronSchedules: []).encoded.utf8))
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

@MainActor
private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return predicate()
}

@MainActor
extension AppModel {
    fileprivate func event(_ id: String) -> String? {
        guard let row = claudeSnapshot.rows.first(where: { $0.session?.cliSessionId == id }),
              case .claude(let input) = claudeSnapshot.input(for: row) else { return nil }
        return input.hook?.last.event
    }
}

@Test @MainActor
func launchReadsTheSessionFilesOffTheMainThreadAndLosesNoEvent() async throws {
    let home = Home()
    defer { home.remove() }
    try home.claude("a")
    try home.write(".pi/agent/sessions/project/p.jsonl", Data(#"{"type":"session","id":"p","cwd":"/project"}"#.utf8))
    let model = AppModel(home: home.url)
    #expect(!model.loaded)
    #expect(model.claudeSnapshot.rows.isEmpty)
    // Both come before the first read ends on the main thread.
    try home.hook("a", "PermissionRequest")
    try home.claude("b")
    #expect(await waitUntil { model.loaded })
    #expect(model.event("a") == "PermissionRequest")
    #expect(model.claudeSnapshot.rows.count == 2)
    #expect(model.piSnapshot.rows.count == 1)
    // The watchers run: a later event shows too.
    try home.hook("a", "PostToolUse")
    #expect(await waitUntil { model.event("a") == "PostToolUse" })
}

@Test @MainActor
func aHookEventReadsNoSessionFile() async throws {
    let home = Home()
    defer { home.remove() }
    try home.claude("a", title: "Old")
    let model = AppModel(home: home.url)
    #expect(await waitUntil { model.loaded })
    // No suspension from here on, so no watcher runs between the writes and the check.
    try home.claude("a", title: "New title")
    try home.hook("a", "PermissionRequest")
    model.hookStatesChanged([home.states.appending(path: "a").path])
    #expect(model.event("a") == "PermissionRequest")
    #expect(model.claudeSnapshot.rows.map(\.title) == ["Old"])
}

/// Claude desktop makes its session folder at its first session, which can be after Rounds starts.
@Test @MainActor
func aSessionFolderMadeAfterLaunchIsReadAndWatched() async throws {
    let home = Home()
    defer { home.remove() }
    let model = AppModel(home: home.url)
    #expect(await waitUntil { model.loaded })
    try home.claude("a")
    try home.hook("a", "PermissionRequest")
    #expect(await waitUntil { model.event("a") == "PermissionRequest" })
    // No hook event from here on: only the watcher of the session folder can find this session.
    try home.claude("b")
    #expect(await waitUntil { model.claudeSnapshot.rows.count == 2 })
}

/// A Codex wait older than the Aged time is Offline, and Why This State gets the same answer.
@Test @MainActor
func anOldCodexWaitIsAged() async throws {
    let home = Home()
    defer { home.remove() }
    let old = Date(timeIntervalSinceNow: -40 * 86400), codex = home.url.appending(path: ".codex")
    try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
    let sqlite = try Process.run(URL(filePath: "/usr/bin/sqlite3"), arguments: [codex.appending(path: "state_5.sqlite").path, """
        CREATE TABLE threads (id TEXT, rollout_path TEXT, updated_at INTEGER, source TEXT, cwd TEXT, title TEXT, archived INTEGER,
          git_branch TEXT, updated_at_ms INTEGER, thread_source TEXT, name TEXT, preview TEXT);
        INSERT INTO threads VALUES ('t', '/none.jsonl', \(Int(old.timeIntervalSince1970)), 'cli', '/project', 'Title', 0, NULL, NULL, 'user', NULL, '');
        """])
    sqlite.waitUntilExit()
    try #require(sqlite.terminationStatus == 0)
    try home.write("state/t", Data(HookLine(at: old, event: "PermissionRequest", detail: "Bash", backgroundTasks: nil, cronSchedules: []).encoded.utf8))
    let model = AppModel(home: home.url)
    model.isCodexRunning = { true }
    #expect(await waitUntil { model.loaded })
    let row = try #require(model.codexSnapshot.rows.first)
    #expect(row.status.state == .offline)
    guard case .codex(_, _, _, let live, let aged) = model.codexSnapshot.input(for: row) else { throw CocoaError(.featureUnsupported) }
    #expect(live && aged)
}

/// A pi session that waits in a herdr pane, and the herdr agent of the same session.
@MainActor
private func piWaitInHerdr(_ home: Home) async throws -> (model: AppModel, pi: SessionRow, agents: [HerdrAgent]) {
    let file = home.url.appending(path: ".pi/agent/sessions/project/p.jsonl").path
    try home.write(".pi/agent/sessions/project/p.jsonl", Data(#"{"type":"session","id":"p","cwd":"/project"}"#.utf8))
    try home.write(".pi/agent/extensions/rounds.ts", Data("old".utf8))
    // No process has this id, so the test reads the environment of none.
    try home.write("pi-state/p", Data("\(Int(Date().timeIntervalSince1970 * 1000))\tblocked\tQuestion\t999999\t\(file)".utf8))
    let model = AppModel(home: home.url, isPi: { _ in true })
    #expect(await waitUntil { model.loaded && model.piOn })
    let pi = try #require(model.piSnapshot.rows.first)
    #expect(pi.status.state == .needsInput)
    let agents = [HerdrAgent(id: "herdr:" + file, paneId: "1", agent: "pi", agentStatus: "blocked", title: "", cwd: "/project",
                             sessionPath: file, parentId: nil)]
    return (model, pi, agents)
}

/// Not the temporary folder: a listing of it gives "/private/var" paths, which pi's state does not name.
private let piHome = URL.cachesDirectory

/// A pi session in a herdr pane shows as itself while herdr does not answer: the same wait, so no second alert.
@Test @MainActor
func aPiWaitKeepsItsAlertWhenHerdrDoesNotAnswer() async throws {
    let home = Home(in: piHome)
    defer { home.remove() }
    let (model, pi, agents) = try await piWaitInHerdr(home)
    var moved: [[String]] = []
    model.learnRows = { _ in }
    model.updateHerdr(agents, .connected(1))
    model.moveWaits = { moved += $0.map { [$0.from, $0.to.id] } }
    model.updateHerdr([], .notRunning)
    model.updateHerdr(agents, .connected(1))
    #expect(moved == [[agents[0].id, pi.id], [pi.id, agents[0].id]])
}

/// The first herdr read fails, and pi asks while the user is at the Mac: the first answer of herdr does not drop the message.
@Test @MainActor
func aPiWaitFromBeforeTheFirstHerdrAnswerIsSent() async throws {
    let home = Home(in: piHome)
    defer { home.remove() }
    let (model, pi, agents) = try await piWaitInHerdr(home)
    var queue = PushQueue()
    model.learnRows = { queue.learn($0) }
    model.moveWaits = { queue.move($0) }
    func sent(_ rows: [SessionRow], idle: TimeInterval) -> [String] {
        queue.check(rows, states: [.needsInput], idle: idle, awayMinutes: 2).map(\.id)
    }
    model.updateHerdr([], .notRunning)
    #expect(sent([], idle: 0).isEmpty)
    #expect(sent([pi], idle: 0).isEmpty)
    model.updateHerdr(agents, .connected(1))
    #expect(sent(model.herdrSnapshot.rows, idle: 0).isEmpty)
    #expect(sent(model.herdrSnapshot.rows, idle: 999) == [agents[0].id])
    #expect(sent(model.herdrSnapshot.rows, idle: 999).isEmpty)
}

/// A question that other tools follow: its call is more than 64 KB before the end of the transcript.
@Test @MainActor
func aQuestionBehindLargeResultsStaysOpen() async throws {
    let home = Home()
    defer { home.remove() }
    try home.claude("a")
    let lines = ["PreToolUse\tAskUserQuestion", "PreToolUse\tRead", "PostToolUse\tRead"].enumerated().map { i, l in
        "\(Int(Date().timeIntervalSince1970 * 1000) - 1000 + i)\t\(l)\t\t\n"
    }
    try home.write("state/a", Data(lines.joined().utf8))
    let big = String(repeating: "x", count: 100_000)
    try home.write(".claude/projects/-project/a.jsonl", Data("""
        {"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"q","name":"AskUserQuestion","input":{}}]}}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"r","content":"\(big)"}]}}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"s","content":"ok"}]}}

        """.utf8))
    let model = AppModel(home: home.url)
    #expect(await waitUntil { model.loaded })
    let row = try #require(model.claudeSnapshot.rows.first)
    guard case .claude(let input) = model.claudeSnapshot.input(for: row) else { throw CocoaError(.featureUnsupported) }
    #expect(input.hook?.last.detail == "AskUserQuestion")
    #expect(input.tail == .waiting("Question"))
}

/// An answer in the user's own words sends no event, and the rest of the turn can push the question and its answer out of the
/// part of the transcript that Rounds reads. The session goes on working; a later question waits again.
@Test @MainActor
func anAnsweredQuestionStaysAnsweredInALongTurn() async throws {
    let home = Home()
    defer { home.remove() }
    try home.claude("a")
    let model = AppModel(home: home.url)
    #expect(await waitUntil { model.loaded })
    let state = home.states.appending(path: "a"), start = Date()
    var hooks: [HookLine] = [], log = ""
    func hook(_ event: String, _ detail: String = "") {
        hooks.append(HookLine(at: start.addingTimeInterval(Double(hooks.count) / 100), event: event, detail: detail, backgroundTasks: nil, cronSchedules: []))
    }
    func entry(_ role: String, _ block: [String: Any]) throws {
        let line = try JSONSerialization.data(withJSONObject: ["type": role, "message": ["role": role, "stop_reason": "tool_use", "content": [block]]])
        log += String(decoding: line, as: UTF8.self) + "\n"
    }
    func call(_ id: String, _ tool: String) throws {
        hook("PreToolUse", tool)
        try entry("assistant", ["type": "tool_use", "id": id, "name": tool, "input": [String: Any]()])
    }
    func result(_ id: String, size: Int = 2) throws {
        try entry("user", ["type": "tool_result", "tool_use_id": id, "content": String(repeating: "x", count: size)])
    }
    func shown() throws -> SessionState {
        try home.write(".claude/projects/-project/a.jsonl", Data(log.utf8))
        try home.write("state/a", Data(hooks.map(\.encoded).joined().utf8))
        model.hookStatesChanged([state.path])
        let row = try #require(model.claudeSnapshot.rows.first)
        guard case .claude(let i) = model.claudeSnapshot.input(for: row) else { throw CocoaError(.featureUnsupported) }
        return classify(ClassifierInput(session: i.session, hook: i.hook, tail: i.tail, claudeRunning: true, now: Date())).state
    }
    /// 1.5 MB of results of another tool, with a check after each.
    func work() throws -> Set<SessionState> {
        var states: Set<SessionState> = []
        for _ in 1...5 {
            try call("r", "Read")
            hook("PostToolUse", "Read")
            try result("r", size: 300_000)
            states.insert(try shown())
        }
        return states
    }
    try call("q1", "AskUserQuestion")
    #expect(try shown() == .needsInput)
    try result("q1")
    try call("r", "Read")
    #expect(try shown() == .working)
    #expect(try work() == [.working])
    // A permission in between hides the answered question; it stays answered.
    hook("PermissionRequest", "Bash")
    #expect(try shown() == .needsInput)
    hook("PostToolUse", "Bash")
    #expect(try work() == [.working])
    // A second question in the same turn. Its event comes before its line in the transcript.
    try call("q2", "AskUserQuestion")
    #expect(try shown() == .needsInput)
    #expect(try work() == [.needsInput])
    try result("q2")
    // A new turn, with a question of its own.
    hook("UserPromptSubmit")
    try entry("user", ["type": "text", "text": "Go on"])
    #expect(try work() == [.working])
    try call("q3", "AskUserQuestion")
    #expect(try work() == [.needsInput])
}

/// Rounds keeps an answer only while the session has hook events.
@Test @MainActor
func anAnswerGoesWithItsSession() async throws {
    let home = Home()
    defer { home.remove() }
    try home.claude("a")
    let now = Int(Date().timeIntervalSince1970 * 1000)
    let hooks = Data("\(now)\tPreToolUse\tAskUserQuestion\t\t\n\(now + 1)\tPreToolUse\tRead\t\t\n".utf8)
    try home.write("state/a", hooks)
    let question = #"{"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"q","name":"AskUserQuestion","input":{}}]}}"# + "\n"
    let answer = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"q","content":"ok"}]}}"# + "\n"
    let transcript = ".claude/projects/-project/a.jsonl"
    try home.write(transcript, Data((question + answer).utf8))
    let model = AppModel(home: home.url)
    #expect(await waitUntil { model.loaded })
    func tail() throws -> LastMessage? {
        model.hookStatesChanged([home.states.appending(path: "a").path])
        guard case .claude(let input) = model.claudeSnapshot.input(for: try #require(model.claudeSnapshot.rows.first)) else { return nil }
        return input.tail
    }
    #expect(try tail() == .inProgress)
    // The question is out of the part that Rounds reads.
    try home.write(transcript, Data(answer.utf8))
    #expect(try tail() == .inProgress)
    try FileManager.default.removeItem(at: home.states.appending(path: "a"))
    _ = try tail()
    try home.write("state/a", hooks)
    #expect(try tail() == .unknown)
}

/// The first check learns the waits from before launch, so it must have the rows of each source that is on.
@Test @MainActor
func aWaitFromBeforeLaunchMakesNoSoundAndANewOneDoes() async throws {
    let home = Home(in: piHome)
    defer { home.remove() }
    func wait(_ id: String) throws {
        let file = home.url.appending(path: ".pi/agent/sessions/project/\(id).jsonl").path
        try home.write("pi-state/\(id)", Data("\(Int(Date().timeIntervalSince1970 * 1000))\tblocked\tQuestion\t999999\t\(file)".utf8))
        try home.write(".pi/agent/sessions/project/\(id).jsonl", Data(#"{"type":"session","id":"\#(id)","cwd":"/project"}"#.utf8))
    }
    try home.write(".pi/agent/extensions/rounds.ts", Data("old".utf8))
    try wait("old")
    let model = AppModel(home: home.url, isPi: { _ in true })
    var queue = PushQueue(), checks: [[String]] = [], sounds: [String] = []
    model.checkRows = { rows in
        checks.append(rows.map(\.title))
        sounds += queue.check(rows, states: [.needsInput], idle: 0, awayMinutes: 0).map(\.id)
    }
    #expect(await waitUntil { model.loaded })
    #expect(checks.first?.count == 1)
    #expect(sounds.isEmpty)
    try wait("new")
    #expect(await waitUntil { !sounds.isEmpty })
    let new = try #require(model.piSnapshot.rows.first { $0.id.contains("new") })
    #expect(sounds == [new.id])
}

/// herdr stops while a pi session waits in its pane: History has one wait, not two.
@Test @MainActor
func aPiWaitCountsOneTimeWhenHerdrStops() async throws {
    let home = Home(in: piHome)
    defer { home.remove() }
    let (model, pi, agents) = try await piWaitInHerdr(home)
    var tracker = WaitTracker()
    model.learnRows = { _ in }
    model.moveWaits = { tracker.move($0) }
    func check(_ rows: [SessionRow], after minutes: Double) -> [WaitInterval] {
        tracker.check(rows, now: pi.status.since.addingTimeInterval(minutes * 60)) { _ in "" }
    }
    model.updateHerdr(agents, .connected(1))
    #expect(check(model.herdrSnapshot.rows, after: 30).isEmpty)
    model.updateHerdr([], .notRunning)
    #expect(check([pi], after: 30).isEmpty)
    #expect(check([], after: 31).map { ($0.duration / 60).rounded() } == [31])
}

/// The move of a pi wait to another row reaches History with no replacement in the model.
@Test @MainActor
func aMovedPiWaitReachesHistory() async throws {
    let home = Home(in: piHome)
    defer { home.remove() }
    let (model, pi, agents) = try await piWaitInHerdr(home)
    model.learnRows = { _ in }
    model.updateHerdr(agents, .connected(1))
    let agent = try #require(model.herdrSnapshot.rows.first)
    #expect(agent.status.since != pi.status.since)
    model.history.check([agent]) { _ in "" }
    model.updateHerdr([], .notRunning)
    model.history.check([pi]) { _ in "" }
    // One wait with its first start; a second wait starts at the since of pi.
    #expect(model.history.tracker.live(now: .distantFuture).map(\.start) == [agent.status.since])
}
