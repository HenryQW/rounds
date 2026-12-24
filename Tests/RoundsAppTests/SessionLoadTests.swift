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

/// A pi session in a herdr pane shows as itself while herdr does not answer: the same wait, so no second alert.
@Test @MainActor
func aPiWaitKeepsItsAlertWhenHerdrDoesNotAnswer() async throws {
    // The build folder: a listing of the temporary folder gives "/private/var" paths, which pi's state does not name.
    let home = Home(in: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../.build").standardizedFileURL)
    defer { home.remove() }
    let file = home.url.appending(path: ".pi/agent/sessions/project/p.jsonl").path
    try home.write(".pi/agent/sessions/project/p.jsonl", Data(#"{"type":"session","id":"p","cwd":"/project"}"#.utf8))
    try home.write(".pi/agent/extensions/rounds.ts", Data("old".utf8))
    // No process has this id, so the test reads the environment of none.
    try home.write("pi-state/p", Data("\(Int(Date().timeIntervalSince1970 * 1000))\tblocked\tQuestion\t999999\t\(file)".utf8))
    let model = AppModel(home: home.url, isPi: { _ in true })
    var moved: [[String]] = []
    model.learnHerdrRows = { _ in }
    model.moveAlerts = { moved += $0.map { [$0.from, $0.to.id] } }
    #expect(await waitUntil { model.loaded && model.piOn })
    let pi = try #require(model.piSnapshot.rows.first)
    #expect(pi.status.state == .needsInput)
    let agents = [HerdrAgent(id: "herdr:" + file, paneId: "1", agent: "pi", agentStatus: "blocked", title: "", cwd: "/project",
                             sessionPath: file, parentId: nil)]
    model.updateHerdr(agents, .connected(1))
    #expect(moved.isEmpty)
    model.updateHerdr([], .notRunning)
    model.updateHerdr(agents, .connected(1))
    #expect(moved == [["herdr:" + file, pi.id], [pi.id, "herdr:" + file]])
}
