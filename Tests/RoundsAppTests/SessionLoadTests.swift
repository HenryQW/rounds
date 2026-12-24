import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

/// A home folder with session files, for `AppModel(home:)`.
@MainActor
private struct Home {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "rounds-app-test-\(UUID().uuidString)")
    var states: URL { url.appending(path: "state") }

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

