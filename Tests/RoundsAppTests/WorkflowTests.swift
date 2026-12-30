import AppKit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing
@testable import AutoGit

/// A record in the temp folder, never the app's. No file is made until a test opens it.
@MainActor private func tempStore() -> SharedStore {
    SharedStore(path: FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())/auto-git.sqlite"))
}

/// Settings in a defaults suite of a temp folder, never the app's.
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
    let model = WorkflowModel(store: tempStore())
    let draft = RouteDraft(index: nil, route: nil)
    draft.owner = " acme "
    draft.recipient = "bot:Builder"
    draft.kinds = [.blocked, .merged]
    model.save(draft, settings: s)
    #expect(draft.error == nil)
    #expect(s.fields.events == EventSettings(command: Orca.command,
                                             routes: [EventRoute(repo: "acme/*", recipient: "bot:Builder", events: [.merged, .blocked])]))
    let again = RouteDraft(index: nil, route: nil)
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
    let model = WorkflowModel(store: tempStore())
    let draft = RouteDraft(index: 0, route: s.fields.events.routes[0])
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
    let model = WorkflowModel(store: tempStore())
    let draft = RouteDraft(index: 0, route: s.fields.events.routes[0])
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
    let model = WorkflowModel(store: tempStore())
    let draft = RouteDraft(index: 0, route: s.fields.events.routes[0])
    s.defaults.set(["events": ["routes": [] as [Any]]], forKey: "houseRules")
    model.save(draft, settings: s)
    #expect(draft.error == "This route changed outside Rounds. Close the sheet and open Edit again.")
    #expect(s.fields.events.routes.isEmpty)
}

/// The model has no notices here, so the record stays closed.
@MainActor @Test func aReviewerWritesOrcasCommandOnlyWhenThereIsNone() throws {
    let (s, cleanup) = try settings([:])
    defer { cleanup() }
    let model = WorkflowModel(store: tempStore())
    model.setReviewer("bot:Checker", settings: s)
    #expect(s.fields.approve.reviewer == "bot:Checker" && s.fields.events.command == Orca.command)
    try s.save { $0.events.command = ["/usr/local/bin/notify"] }
    model.setReviewer("bot:Other", settings: s)
    #expect(s.fields.approve.reviewer == "bot:Other" && s.fields.events.command == ["/usr/local/bin/notify"])
    // Use Orca: the same bot, with no None in between.
    try s.save { $0.events.command = [] }
    model.setReviewer("bot:Other", settings: s)
    #expect(s.fields.approve.reviewer == "bot:Other" && s.fields.events.command == Orca.command)
    try s.save { $0.events.command = [] }
    model.setReviewer("", settings: s)
    #expect(s.fields.approve.reviewer == "" && s.fields.events.command == [])
}

/// The settings come from the user defaults again, as after a restart.
@MainActor private func restarted(_ s: SettingsModel) -> ConfigFields {
    let model = SettingsModel(defaults: s.defaults, importing: URL(filePath: "/nonexistent/config.json"))
    model.load()
    return model.fields
}

/// A review for an earlier bot has no more tries. The record is a file of this test, never the app's.
@MainActor @Test func askABotSavesNoBotAndSendsNothing() throws {
    let (s, cleanup) = try settings(["approve": ["review_body": "Looks good"]])
    defer { cleanup() }
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let shared = SharedStore(path: folder.appending(path: "auto-git.sqlite"))
    let record = try shared.get()
    let pr = ApproveCandidate(number: 12, url: URL(string: "https://github.com/acme/api/pull/12")!, repo: "acme/api",
                              author: "alice", isDraft: false, base: "dev", headOid: "a1", rollupState: nil)
    try record.apply(Events.review(pr, reviewer: "bot:Old", reasons: [], config: ConfigFields(), at: Date()), at: Date())
    for _ in 0..<Events.maxTries {
        _ = try record.eventFailed(try #require(try record.eventNotices().first), error: "x", at: Date())
    }
    let model = WorkflowModel(store: shared)
    model.reload()
    var sweeps = 0
    model.sendEvents = { sweeps += 1 }

    model.setAsksBot(true, settings: s)
    #expect(s.fields.approve.reviewer == "bot:" && s.fields.events.command.isEmpty)
    #expect(try sweeps == 0 && record.eventNotices().map(\.tries) == [Events.maxTries])
    model.setReviewer("bot:Checker", settings: s)
    #expect(try sweeps == 1 && record.eventNotices().map(\.tries) == [0])
    model.setAsksBot(true, settings: s)
    #expect(s.fields.approve.reviewer == "bot:Checker")
    model.setAsksBot(false, settings: s)
    #expect(s.fields.approve.reviewer == "" && s.fields.approve.reviewBody == "Looks good" && sweeps == 1)
}

@MainActor @Test func noBotPickedStaysNoBotAfterARestart() throws {
    let (s, cleanup) = try settings([:])
    defer { cleanup() }
    WorkflowModel(store: tempStore()).setAsksBot(true, settings: s)
    let c = restarted(s)
    #expect(c.approve.reviewer == "bot:" && c.approve.needsBot)
    #expect(!Pass.approveRuns({ var a = c.approve; a.authors = ["bob"]; return a }(), includeOff: false))
}

@MainActor @Test func theCommandLineDryRunSaysThatNoBotIsPicked() {
    let pr = ApproveCandidate(number: 12, url: URL(string: "https://github.com/acme/api/pull/12")!, repo: "acme/api",
                              author: "alice", isDraft: false, base: "dev", headOid: "a1", rollupState: nil)
    func line(_ reviewer: String) -> String {
        var c = ConfigFields()
        (c.approve.enabled, c.approve.reviewer) = (true, reviewer)
        return CLI.line(.review(pr, reviewer: reviewer, reasons: []), c)
    }
    #expect(line(ApproveSettings.noBot) == "would ask a bot to review https://github.com/acme/api/pull/12 (alice) [no bot picked]")
    #expect(line("bot:Checker") == "would ask bot:Checker to review https://github.com/acme/api/pull/12 (alice)")
}

@MainActor @Test func theBotMenuHasNoEmptyChoice() {
    let bots = [Orca.Bot(name: "Checker", specialty: "")]
    func menu(_ recipient: String) -> [String] {
        BotPicker(title: "Bot", recipient: .constant(recipient), bots: bots).choices.map { "\($0.recipient)=\($0.text)" }
    }
    #expect(menu("bot:") == ["bot:=Choose a Bot", "bot:Checker=Checker"])
    #expect(menu("bot:Checker") == ["bot:Checker=Checker"])
}

@MainActor @Test func aBotThatOrcaDoesNotListStays() {
    for bots in [nil, [], [Orca.Bot(name: "Checker", specialty: "")]] as [[Orca.Bot]?] {
        let choices = BotPicker(title: "Bot", recipient: .constant("bot:Gone"), bots: bots).choices
        #expect(choices.first?.recipient == "bot:Gone" && choices.first?.text == "bot:Gone")
    }
}

@MainActor private var noFocus: FlowFocus {
    FlowFocus(shown: nil, keyboard: FocusState<FlowSetting?>().projectedValue, spoken: AccessibilityFocusState<FlowSetting?>().projectedValue)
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
        let model = WorkflowModel(store: tempStore())
        model.notices = notices
        model.orca = orca
        if empty { try s.save { $0.events.routes = [] } } else { try s.save { $0.events = try! ConfigDocument(dictionary: rules).fields.events } }
        for dark in [false, true] {
            let content = Form { WorkflowSection(model: model, settings: s, focus: noFocus) }.formStyle(.grouped)
            try render(content, dark: dark, to: dir.appending(path: "workflow-\(name)\(dark ? "-dark" : "").png"))
        }
    }
    let review = Events.review(ApproveCandidate(number: 12, url: URL(string: "https://github.com/acme/api/pull/12")!, repo: "acme/api",
                                                author: "alice", isDraft: false, base: "dev", headOid: "a1", rollupState: nil),
                               reviewer: "bot:Checker", reasons: [], config: s.fields, at: now)
    guard case .queue(let payload, let state) = review else { return }
    for (name, reviewer, command, tries) in [("none", "", Orca.command, 0), ("sent", "bot:Checker", Orca.command, 0),
                                             ("error", "bot:Checker", Orca.command, 5), ("no-bot", ApproveSettings.noBot, [], 5),
                                             ("no-command", "bot:Checker", [], 0)] {
        let model = WorkflowModel(store: tempStore())
        model.orca = .running
        model.notices = [EventNotice(repo: "acme/api", number: 12, state: state, payload: payload, tries: tries, at: now,
                                     error: tries > 0 ? error : nil, sentAt: tries > 0 ? nil : now)]
        try s.save { $0.approve.reviewer = reviewer; $0.events.command = command }
        for dark in [false, true] {
            let content = Form { Section { ReviewerRows(model: model, settings: s, focus: noFocus) } }.formStyle(.grouped)
            try render(content, dark: dark, to: dir.appending(path: "reviewer-\(name)\(dark ? "-dark" : "").png"))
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
