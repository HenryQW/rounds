import AppKit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing
@testable import AutoGit

/// Settings in a defaults suite of a temp folder, never the app's. The model never opens the record here: no test
/// changes the bot of a route, which is the one save that writes to the record.
@MainActor private func settings(_ rules: [String: Any]) throws -> (SettingsModel, cleanup: () -> Void) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = folder.appending(path: "settings").path
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.set(rules, forKey: "houseRules")
    let model = SettingsModel(defaults: defaults, importing: folder.appending(path: "config.json"))
    model.load()
    return (model, { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) })
}

@MainActor @Test func addOwnerWritesAnOwnerRouteAndOrcasCommand() throws {
    let (s, cleanup) = try settings([:])
    defer { cleanup() }
    let model = WorkflowModel(store: SharedStore())
    let draft = RouteDraft(route: nil)
    draft.owner = " acme "
    draft.recipient = "bot:Builder"
    draft.kinds = [.blocked, .merged]
    model.save(draft, settings: s)
    #expect(draft.error == nil)
    #expect(s.fields.events == EventSettings(command: Orca.command,
                                             routes: [EventRoute(repo: "acme/*", recipient: "bot:Builder", events: [.merged, .blocked])]))
    let again = RouteDraft(route: nil)
    again.owner = "ACME"
    again.recipient = "bot:Other"
    model.save(again, settings: s)
    #expect(again.error == #""ACME" is already in the list."#)
    again.owner = "-acme"
    model.save(again, settings: s)
    #expect(again.error == ConfigError.invalidLogin("-acme").errorDescription)
    #expect(s.fields.events.routes.count == 1)
}

@MainActor @Test func editKeepsTheRepoAndBaseOfARouteThatIsNotAnOwner() throws {
    let (s, cleanup) = try settings(["events": ["command": ["/usr/local/bin/notify"],
                                                "routes": [["repo": "acme/api", "base": "dev", "recipient": "bot:A"]]]])
    defer { cleanup() }
    let model = WorkflowModel(store: SharedStore())
    let draft = RouteDraft(route: s.fields.events.routes[0])
    #expect(draft.fixed?.name == "acme/api, base dev")
    draft.kinds = [.mergeFailed]
    model.save(draft, settings: s)
    #expect(s.fields.events == EventSettings(command: ["/usr/local/bin/notify"],
                                             routes: [EventRoute(repo: "acme/api", base: "dev", recipient: "bot:A", events: [.mergeFailed])]))
}

@MainActor @Test func editKeepsAnEmptyCommandAndAChangeMadeOutside() throws {
    let rules: [String: Any] = ["events": ["routes": [["repo": "acme/*", "recipient": "bot:A"]]]]
    let (s, cleanup) = try settings(rules)
    defer { cleanup() }
    let model = WorkflowModel(store: SharedStore())
    let draft = RouteDraft(route: s.fields.events.routes[0])
    draft.kinds = [.merged]
    // Another writer adds a route after Settings loaded.
    s.defaults.set(["events": ["routes": [["repo": "acme/*", "recipient": "bot:A"], ["repo": "other/*", "recipient": "bot:B"]]]],
                   forKey: "houseRules")
    model.save(draft, settings: s)
    #expect(draft.error == nil)
    #expect(s.fields.events == EventSettings(command: [], routes: [EventRoute(repo: "acme/*", recipient: "bot:A", events: [.merged]),
                                                                   EventRoute(repo: "other/*", recipient: "bot:B")]))
}

@MainActor @Test func editOfARouteRemovedOutsideChangesNothing() throws {
    let (s, cleanup) = try settings(["events": ["routes": [["repo": "acme/*", "recipient": "bot:A"]]]])
    defer { cleanup() }
    let model = WorkflowModel(store: SharedStore())
    let draft = RouteDraft(route: s.fields.events.routes[0])
    s.defaults.set(["events": ["routes": [] as [Any]]], forKey: "houseRules")
    model.save(draft, settings: s)
    #expect(draft.error == "This route changed outside Rounds. Close the sheet and open Edit again.")
    #expect(s.fields.events.routes.isEmpty)
    // A second Save finds the route by value, so it neither crashes nor changes another route.
    s.defaults.set(["events": ["routes": [["repo": "other/*", "recipient": "bot:B"]]]], forKey: "houseRules")
    model.save(draft, settings: s)
    #expect(draft.error == "This route changed outside Rounds. Close the sheet and open Edit again.")
    #expect(s.fields.events.routes == [EventRoute(repo: "other/*", recipient: "bot:B")])
}

/// With `ROUNDS_RENDER_DIR` set: the Orca bots section in its four states, light and dark, for a look at the layout.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"] != nil))
func renderWorkflow() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"]!)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let rules: [String: Any] = ["events": ["command": Orca.command, "routes": [
        ["repo": "acme/*", "recipient": "bot:Builder"],
        ["repo": "acme-labs/*", "recipient": "bot:Reviewer", "enabled": false, "events": ["merged"]],
    ]]]
    let (s, cleanup) = try settings(rules)
    defer { cleanup() }
    let now = Date()
    func notice(_ number: Int, tries: Int = 0, error: String? = nil, sent: Bool = false) -> EventNotice {
        let payload = EventPayload(kind: .merged, recipient: "bot:Builder", repo: "acme/api", number: number, title: "t",
                                   url: URL(string: "https://github.com/acme/api/pull/\(number)")!, base: "dev", headBranch: nil,
                                   headSHA: "", mergeCommitSHA: nil, mergeMethod: "squash", author: nil, approvers: [], reasons: [],
                                   error: nil, ticket: nil, at: "")
        return EventNotice(repo: "acme/api", number: number, state: "merged", payload: payload, tries: tries, at: now,
                           error: error, sentAt: sent ? now : nil)
    }
    let error = "status 1: There is no bot named Bulder on this computer (its bots: Builder, Reviewer)."
    let states: [(String, [EventNotice], Orca.State, Bool)] = [
        ("normal", [notice(1220, sent: true)], .running, false),
        ("error", [notice(860, tries: 5, error: error)], .running, false),
        ("orca-off", [notice(1229), notice(881)], .notRunning, false),
        ("empty", [], .running, true),
    ]
    for (name, notices, orca, empty) in states {
        let model = WorkflowModel(store: SharedStore())
        model.notices = notices
        model.orca = orca
        if empty { try s.save { $0.events.routes = [] } } else { try s.save { $0.events = try! ConfigDocument(dictionary: rules).fields.events } }
        for dark in [false, true] {
            let content = Form { WorkflowSection(model: model, settings: s) }.formStyle(.grouped)
            try render(content, dark: dark, to: dir.appending(path: "workflow-\(name)\(dark ? "-dark" : "").png"))
        }
    }
    let row = FailedNoticeRowContent(notice(860, tries: 5, error: error)).padding(16).frame(width: 400, alignment: .topLeading)
    try render(row, dark: false, to: dir.appending(path: "last-call-row.png"))
}

@MainActor private func render(_ content: some View, dark: Bool, to url: URL) throws {
    let view = NSHostingView(rootView: content.frame(width: 640, height: 360))
    view.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    try #require(image.representation(using: .png, properties: [:])).write(to: url)
}
