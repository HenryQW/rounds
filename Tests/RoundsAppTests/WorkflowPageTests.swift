import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
@testable import RoundsUI
import SwiftUI
import Testing

private func route(_ repo: String, _ bot: String = "Builder", base: String? = nil, on: Bool = true, _ events: [EventKind] = EventKind.routable) -> EventRoute {
    EventRoute(repo: repo, base: base, recipient: "bot:\(bot)", enabled: on, events: events)
}

private func route(_ repo: String, _ events: [EventKind]) -> EventRoute { route(repo, "Builder", events) }

private let acme = route("acme/*"), labs = route("acme-labs/*", "Reviewer", [.merged]), noa = route("noa-lind/*", on: false)

private func config(_ routes: [EventRoute], command: [String] = Orca.command, _ change: (inout MergeSettings) -> Void = { $0.enabled = true }) -> ConfigFields {
    var c = ConfigFields()
    c.events = EventSettings(command: command, routes: routes)
    change(&c.merge)
    return c
}

@MainActor extension Hosted {
    fileprivate convenience init(_ routes: [EventRoute], command: [String] = Orca.command, orca: Orca.State = .running) throws {
        Element.turnOn()
        try self.init(.workflow, orca: orca) { $0 = config(routes, command: command) }
        window.setContentSize(NSSize(width: 700, height: 1000))
        settle()
    }

    fileprivate var routes: [EventRoute] { saved.events.routes }

    fileprivate func control(_ label: String, _ role: String = "AXButton") throws -> Element {
        try #require(elements.first { $0.label == label && $0.role == role }, "\(label)")
    }

    fileprivate func check(_ label: String) throws {
        try control(label, "AXCheckBox").press()
        settle()
    }

    fileprivate func bot(of owner: String) throws -> String { try control("Bot for \(owner)", "AXPopUpButton").text }

    /// Picks a bot on the line that the page shows. SwiftUI draws the picker itself and opens a real menu for a press, so this
    /// writes to the binding of the picker.
    fileprivate func pick(_ bot: String, for owner: String) throws {
        let shown = model.fields.events.routes, i = try #require(shown.firstIndex { $0.name == owner })
        #expect(try self.bot(of: owner) == Orca.name(of: shown[i].recipient))
        SettingsView(model: model, workflow: workflow, content: .page(.workflow)).recipient(shown[i], at: i).wrappedValue = "bot:\(bot)"
        settle()
    }

    fileprivate func steps(_ before: [EventRoute], _ after: [EventRoute], _ change: () throws -> Void, at place: SourceLocation = #_sourceLocation) rethrows {
        #expect(routes == before, sourceLocation: place)
        try change()
        settle()
        #expect(routes == after, sourceLocation: place)
        undo()
        #expect(routes == before, sourceLocation: place)
        undo(redo: true)
        #expect(routes == after, sourceLocation: place)
        undo()
        #expect(routes == before && model.fields.events.routes == before, sourceLocation: place)
    }

    fileprivate func save(_ index: Int?, owner: String, bot: String, _ kinds: Set<EventKind> = Set(EventKind.routable)) -> RouteDraft {
        let draft = RouteDraft(index: index, route: index.map { routes[$0] })
        (draft.owner, draft.recipient, draft.kinds) = (owner, "bot:\(bot)", kinds)
        workflow.save(draft, settings: model)
        return draft
    }
}

@MainActor @Test func eachChangeOfALineChangesOnlyItsRouteAndUndoBringsItBack() throws {
    let all = [acme, labs, noa], page = try Hosted(all)
    defer { page.close() }
    func with(_ i: Int, _ change: (inout EventRoute) -> Void) -> [EventRoute] { var r = all; change(&r[i]); return r }
    try page.steps(all, with(0) { $0.recipient = "bot:Reviewer" }) { try page.pick("Reviewer", for: "acme") }
    try page.steps(all, with(1) { $0.events = [.merged, .mergeFailed] }) { try page.check("Merge failed for acme-labs") }
    try page.steps(all, with(0) { $0.events = [.merged, .mergeFailed] }) { try page.check("Blocked for acme") }
    try page.steps(all, with(2) { $0.enabled = true }) { try page.toggle("Send notices for noa-lind") }
    try page.steps(all, with(1) { $0.enabled = false }) { try page.toggle("Send notices for acme-labs") }
    page.steps(all, [acme, noa]) { page.workflow.remove(labs, at: 1, settings: page.model) }
    page.steps(all, all + [route("acme-web/*", [.blocked])]) { #expect(page.save(nil, owner: "acme-web", bot: "Builder", [.blocked]).error == nil) }
    page.steps(all, with(1) { $0.repo = "acme-web/*" }) { #expect(page.save(1, owner: "acme-web", bot: "Reviewer", [.merged]).error == nil) }
}

/// A route by hand, with a full repo, a base, a key that Rounds does not know, and a bot that Orca does not list.
private var byHand: [String: Any] { ["repo": "acme/api", "base": "release", "recipient": "bot:Gone", "enabled": true, "events": ["blocked"],
                                     "note": ["by": "noa-lind", "since": 3] as [String: Any]] }
private var plain: [String: Any] { ["repo": "acme/*", "recipient": "bot:Builder", "enabled": true, "events": ["merged", "blocked"], "team": "web"] }

@MainActor @Test func aKeyThatRoundsDoesNotKnowStaysThroughEachChange() throws {
    let page = try Hosted([])
    defer { page.close() }
    page.model.defaults.set(["events": ["command": Orca.command, "routes": [plain, byHand]]], forKey: "houseRules")
    page.model.load()
    page.settle()
    var stored: NSArray { ((page.model.defaults.object(forKey: "houseRules") as? [String: Any])?["events"] as? [String: Any])?["routes"] as? NSArray ?? [] }
    func check(_ want: [[String: Any]], at place: SourceLocation = #_sourceLocation) { #expect(stored.isEqual(to: want), "\(stored)", sourceLocation: place) }
    func steps(_ after: [[String: Any]], _ change: () throws -> Void, at place: SourceLocation = #_sourceLocation) rethrows {
        try change()
        page.settle()
        check(after, at: place)
        page.undo()
        check([plain, byHand], at: place)
    }
    func with(_ d: [String: Any], _ key: String, _ value: Any) -> [String: Any] { var d = d; d[key] = value; return d }
    try steps([with(plain, "enabled", false), byHand]) { try page.toggle("Send notices for acme") }
    try steps([plain, with(byHand, "recipient", "bot:Builder")]) { try page.pick("Builder", for: "acme/api, base release") }
    try steps([plain, with(byHand, "events", ["merged", "blocked"])]) { try page.check("Merged for acme/api, base release") }
    try steps([plain, with(byHand, "enabled", false)]) { try page.toggle("Send notices for acme/api, base release") }
    steps([plain]) { page.workflow.remove(page.routes[1], at: 1, settings: page.model) }
    steps([with(plain, "repo", "acme-web/*"), byHand]) { #expect(page.save(0, owner: "acme-web", bot: "Builder", [.merged, .blocked]).error == nil) }
}

@MainActor @Test func aClickAfterAnOutsideChangeFindsItsRouteOrWritesNothing() throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    // The page does not know the new first route yet.
    page.storeFields { $0.events.routes = [noa, acme, labs] }
    try page.toggle("Send notices for acme")
    var off = acme
    off.enabled = false
    #expect(page.routes == [noa, off, labs])
    page.undo()
    #expect(page.routes == [noa, acme, labs])

    let changed = route("acme-labs/*", "Other", [.merged])
    for (i, outside) in [[noa], [noa, changed]].enumerated() {
        page.storeFields { $0.events.routes = [noa, labs] }
        page.model.load()
        page.settle()
        page.storeFields { $0.events.routes = outside }
        switch i {
        case 0: try page.pick("Builder", for: "acme-labs")
        default: try page.check("Blocked for acme-labs")
        }
        #expect(page.routes == outside)
        page.undo()
        #expect(page.routes == outside)
    }
    page.storeFields { $0.events.routes = [changed] }
    page.workflow.remove(labs, at: 0, settings: page.model)
    #expect(page.routes == [changed])
}

/// The sheet keeps the route that it opened with, also after the list of the page changed under it.
@MainActor @Test func editAfterAnOutsideChangeDoesNotChangeAnotherRoute() throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    let draft = RouteDraft(index: 0, route: acme)
    draft.recipient = "bot:Reviewer"
    page.storeFields { $0.events.routes = [noa, labs] }
    page.model.load()
    page.workflow.save(draft, settings: page.model)
    #expect(draft.error?.hasPrefix("This route changed outside Rounds.") == true && page.routes == [noa, labs])
}

@MainActor @Test func undoEndsWithThePage() throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    page.workflow.remove(acme, at: 0, settings: page.model)
    page.show(.autoMerge)
    page.show(.workflow)
    page.window.undoManager?.undo()
    page.settle()
    #expect(page.routes == [labs])
}

@MainActor @Test func twoRoutesForOneOwnerKeepTheirOwnValues() throws {
    let same = [route("acme/*"), route("ACME/*", "Reviewer"), route("ACME/*", "Reviewer")], page = try Hosted(same)
    defer { page.close() }
    #expect(page.texts.filter { $0 == "An earlier line takes each PR of this one." }.count == 2)
    page.workflow.setOn(false, same[2], at: 2, settings: page.model)
    #expect(page.routes.map(\.enabled) == [true, true, false])
    #expect(page.save(nil, owner: "Acme", bot: "Builder").error == #""Acme" is already in the list."#)
    #expect(page.routes.count == 3)
}

@MainActor @Test func theLastEventOfARouteStaysAndARouteWithNoneCanGetOne() throws {
    let none = route("noa-lind/*", []), page = try Hosted([labs, none])
    defer { page.close() }
    #expect(try !page.control("Merged for acme-labs", "AXCheckBox").isEnabled && page.control("Blocked for acme-labs", "AXCheckBox").isEnabled)
    page.workflow.setEvent(.merged, false, labs, at: 0, settings: page.model)
    #expect(page.routes == [labs, none])
    for kind in EventKind.routable { #expect(try page.control("\(kind.title) for noa-lind", "AXCheckBox").isEnabled) }
    try page.check("Blocked for noa-lind")
    #expect(page.routes == [labs, route("noa-lind/*", [.blocked])])
}

@MainActor @Test func aBotThatOrcaDoesNotListStaysSaved() throws {
    let gone = route("noa-lind/*", "Gone"), page = try Hosted([gone, acme])
    defer { page.close() }
    #expect(try page.bot(of: "noa-lind") == "Gone")
    try page.toggle("Send notices for acme")
    #expect(page.routes[0] == gone)
}

@MainActor @Test func aNewBotOnTheLineGetsTheNoticesThatAreNotSent() throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    let record = try page.store.get(), c = page.saved
    for repo in ["acme/web", "acme-labs/site"] {
        for change in Events.changes(prs: [], merges: [(samplePR(repo), nil)], config: c, at: .now) { try record.apply(change, at: .now) }
    }
    for notice in try record.eventNotices() { for _ in 0..<Events.maxTries { _ = try record.eventFailed(notice, error: "no", at: .now) } }
    page.workflow.reload()
    page.settle()
    var sweeps = 0
    page.workflow.sendEvents = { sweeps += 1 }
    _ = try page.control("Send Again for acme")
    try page.pick("Reviewer", for: "acme")
    #expect(try Dictionary(uniqueKeysWithValues: record.eventNotices().map { ($0.repo, $0.tries) }) == ["acme/web": 0, "acme-labs/site": Events.maxTries])
    #expect(sweeps == 1)
    _ = try page.control("Send Test for acme")
    try page.control("Send Again for acme-labs").press()
    #expect(try record.eventNotices().map(\.tries) == [0, 0] && sweeps == 2)
}

@MainActor @Test func sendTestGoesToTheBotOfItsLineAndItsResultGoesWithTheBot() async throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    page.orca.sendError = "no such bot"
    try page.control("Send Test for acme-labs").press()
    // A task of the main actor runs only while the test waits.
    for _ in 0..<200 where !page.workflow.testing.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    page.settle()
    #expect(page.orca.sent.map(\.recipient) == ["bot:Reviewer"] && page.orca.sent.map(\.kind) == [.test])
    #expect(page.texts.contains("Test not sent: no such bot."))
    try page.pick("Builder", for: "acme-labs")
    #expect(!page.texts.contains("Test not sent: no such bot."))
}

@MainActor @Test func thePageSaysWhyNoBotGetsANotice() throws {
    for (routes, command, line) in [([], Orca.command, "Empty: none. No bot gets a notice about your PRs."),
                                    ([acme], [], "The event command is empty, so no bot gets a notice about your PRs."),
                                    ([noa], Orca.command, "Each owner that gets a PR is off, so no bot gets a notice about your PRs."),
                                    // The second line is on and has events, but the first one takes each PR.
                                    ([route("acme/*", []), acme], Orca.command, "No owner that gets a PR and is on has an event, so no bot gets a notice about your PRs.")] {
        let page = try Hosted(routes, command: command)
        defer { page.close() }
        #expect(page.texts.contains(line))
        #expect(!page.texts.contains { $0.hasPrefix("No notice") || $0.hasPrefix("Waits") || $0.hasPrefix("Not sent") })
    }
}

@MainActor @Test func theWarningAndSendTestFollowOrca() throws {
    let warning = "Orca is not running. House Rules keeps each notice and sends it when Orca opens."
    for (state, says) in [(Orca.State.running, false), (.notRunning, true)] {
        let page = try Hosted([acme], orca: state)
        defer { page.close() }
        #expect(page.texts.contains(warning) == says && page.elements.contains { $0.label == "Open Orca" } == says)
        #expect(try page.control("Send Test for acme").isEnabled != says)
    }
}

/// The state before the first Add Owner: the sheet has no bot to pick, and the page says why.
@MainActor @Test func withNoCommandThePageSaysThatOrcaIsClosedAndKeepsNoNotice() throws {
    for (state, line) in [(Orca.State.notRunning, "Orca is not running. Open it to pick a bot or to send a test."),
                          (.notInstalled, "Orca not found. Install it to pick a bot or to send a test.")] {
        let page = try Hosted([], command: [], orca: state)
        defer { page.close() }
        #expect(page.texts.contains(line) && page.elements.contains { $0.label == "Open Orca" } == (state == .notRunning))
        #expect(!page.texts.contains { $0.contains("keeps each notice") })
    }
}

@MainActor @Test func eachCommandOfTheMenuActsOnItsLine() async throws {
    let page = try Hosted([acme, labs])
    defer { page.close() }
    // A press on "..." opens a real menu, so the commands show as buttons here.
    page.show(VStack { SettingsView(model: page.model, workflow: page.workflow, content: .page(.workflow)).menuItems(labs, at: 1, routes: page.routes) })
    try page.control("Edit…").press()
    #expect(page.workflow.draft?.index == 1 && page.workflow.draft?.route == labs)
    try page.control("Send Test").press()
    for _ in 0..<200 where !page.workflow.testing.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(page.orca.sent.map(\.recipient) == ["bot:Reviewer"])
    try page.control("Remove").press()
    #expect(page.routes == [acme])
}

@MainActor @Test(arguments: [AutoGitSettingsPage.workflow, .autoApprove]) func theBotsLoadWhenOrcaOpens(_ shown: AutoGitSettingsPage) async throws {
    let page = try Hosted([acme], orca: .notRunning)
    defer { page.close() }
    page.show(shown)
    let bots = page.orca.bots
    page.orca.bots = []
    await page.workflow.loadBots()
    page.settle()
    #expect(page.workflow.bots == [])
    (page.orca.bots, page.orca.state, page.workflow.orca) = (bots, .running, .running)
    for _ in 0..<100 where page.workflow.bots != bots {
        page.settle(0.01)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(page.workflow.bots == bots)
}

@MainActor @Test(arguments: [420.0, 700, 1000]) func eachControlHasItsNameAndIsInTheWindow(_ width: Double) throws {
    let page = try Hosted([acme, labs, route("a-very-long-organization-name-of-acme/*", base: "release")])
    defer { page.close() }
    page.window.setContentSize(NSSize(width: width, height: 1200))
    page.settle()
    let controls = page.elements.filter { ["AXCheckBox", "AXPopUpButton", "AXButton", "AXMenuButton"].contains($0.role) }
    let names = ["acme", "acme-labs"].flatMap { o in
        ["Send notices for \(o)", "Bot for \(o)", "Send Test for \(o)", "More commands for \(o)", "Merged for \(o)", "Blocked for \(o)", "Merge failed for \(o)"]
    }
    #expect(Array(controls.map(\.label).prefix(15)) == ["Add Owner…"] + names)
    let frame = page.window.convertToScreen(page.window.contentView!.frame)
    for control in controls { #expect(control.frame.minX >= frame.minX && control.frame.maxX <= frame.maxX, "\(control.label)") }
    let rule = WorkflowRule(page.model.fields)
    for outcome in rule.when.outcomes + rule.tell.outcomes { #expect(page.texts.contains(outcome.phrase)) }
    #expect(page.texts.contains("Merged: House Rules merged your PR, in a pass or from My PRs."))
}

@MainActor @Test(arguments: [370.0, 560, 700]) func aLongNameStaysInItsLineAndALongBotInTheBox(_ width: Double) throws {
    let long = route("a-very-long-organization-name-of-acme/a-long-repository", "A bot with a name of 34 letters ok", base: "release-2026")
    let page = try Hosted([long, labs])
    defer { page.close() }
    page.window.appearance = NSAppearance(named: .aqua)
    page.window.setContentSize(NSSize(width: width, height: 1200))
    page.settle()
    let frame = page.window.convertToScreen(page.window.contentView!.frame)
    let bot = try page.control("Bot for \(long.name)", "AXPopUpButton").frame
    // The box ends 20 pt before the window.
    #expect(bot.maxX <= frame.maxX - 20 && bot.width > 60, "\(bot) in \(frame)")
    guard width > 560 else { return }
    let top = try page.control("Send notices for \(long.name)", "AXCheckBox").frame, next = try page.control("Send notices for acme-labs", "AXCheckBox").frame
    // The names are 98 pt wide and end 8 pt before the controls. Under the two lines of the name is nothing.
    let below = NSRect(x: top.minX - 104, y: next.maxY + 2, width: 96, height: top.midY - 28 - next.maxY - 2)
    #expect(below.height > 4)
    #expect(try pixels(page, below) { $0.brightnessComponent < 0.6 } == 0)
}

// MARK: The rule against the pass

private func on(_ change: (inout MergeSettings) -> Void = { _ in }) -> ConfigFields { config([acme]) { $0.enabled = true; change(&$0) } }

private let labelled = on {
    ($0.branches, $0.stagingPaused, $0.requireLabel) = ([MergeBranch(base: "dev", label: "go"), MergeBranch(base: "staging")], true, "ready")
}

private let mergeConfigs = [on(), on { $0.enabled = false }, on { $0.branches = [] }, on { $0.allowWithoutChecks = true }, labelled]

/// The words of When for each PR that `Events.changes` tells about or stays silent on.
@Test(arguments: mergeConfigs) func whenTellsTheReasonsOfThePass(_ c: ConfigFields) throws {
    let s = c.merge
    func words(_ b: MergeBlock) -> String { b == .mergeState("UNSTABLE") ? "a check is not" : b.noticeReason }
    var any: Set<String> = [], auto: Set<String> = [], silent: Set<String> = [], waits = 0
    for base in ["dev", "staging", "other"] {
        for labels in [[], ["ready"], ["go"], ["ready", "go"]] {
            for p in prVariants("acme/web", base: base, labels: labels) where p.mergeStateStatus != "HAS_HOOKS" {
                let blocks = MergeRules.blocks(p, settings: s)
                let isForAutoMerge = s.enabled && p.reviewDecision == "APPROVED" && s.bases.contains(base) && (s.requireLabel.isEmpty || labels.contains(s.requireLabel))
                switch Events.changes(prs: [p], merges: [], config: c, at: .distantPast).first {
                case .queue(let notice, _):
                    let told = Set(blocks.filter { notice.reasons.contains($0.text) }.map(words))
                    if isForAutoMerge { auto.formUnion(told) } else { any.formUnion(told) }
                case .clear: if isForAutoMerge || !s.enabled || s.bases.isEmpty { silent.formUnion(blocks.map(words)) } else { silent.formUnion(blocks.filter { [.base, .approval, .label, .baseLabel, .staging, .draft].contains($0.check) }.map(words)) }
                case nil: waits += 1
                }
            }
        }
    }
    let rule = WorkflowRule(c), blocked = try #require(rule.events.first { $0.kind == .blocked })
    #expect(waits > 0 && rule.when.outcomes.map(\.part.title) == ["No notice", "Waits"])
    #expect(any == ["CI failing", "merge conflicts"])
    #expect(blocked.texts[0] == .init(head: "Any PR of yours:", text: "CI failing or merge conflicts."))
    let never = rule.when.outcomes[0].text
    if s.enabled && !s.bases.isEmpty {
        for word in ["no checks", "blocked by branch protection", "a check is not", "behind base", "open review thread", "unknown merge method"] {
            #expect(blocked.texts[1].text.contains(word) == auto.contains(word), "\(word)")
        }
        for word in ["draft", "not approved", "other base", "label missing", "staging paused"] {
            #expect(never.contains(word) == silent.contains(word), "\(word)")
        }
        #expect(silent.isSubset(of: ["draft", "not approved", "other base", "label missing", "staging paused"]))
    } else {
        #expect(blocked.texts.count == 1 && blocked.help.isEmpty)
        #expect(never == "already told, draft, or only a reason other than CI failing and merge conflicts")
    }
}

@Test func whenSaysItsWords() throws {
    let plain = WorkflowRule(config([acme])), withLabel = WorkflowRule(labelled)
    #expect(plain.events[1].texts[1] == .init(head: "A PR for Auto Merge:", text: "also no checks, blocked by branch protection, behind base, open review thread, "
        + "unknown merge method, or CI is green but GitHub says that a check is not."))
    #expect(plain.events[1].help == "A PR for Auto Merge is approved and goes into a base branch of Auto Merge.")
    #expect(withLabel.events[1].help == "A PR for Auto Merge is approved, goes into a base branch of Auto Merge and has the label ready."
        + " While it waits for the label of its base, \"blocked by branch protection\" and \"CI is green but GitHub says that a check is not\" give no notice.")
    #expect(plain.when.outcomes.map(\.text) == ["already told, draft, or only another reason: other base, not approved", "blocked while CI runs or the merge state is not known yet"])
}

private let eventConfigs = [
    config([acme]),
    config([acme]) { $0.enabled = false },
    config([acme, labs]),
    config([route("acme/api", "Reviewer", base: "dev"), acme]),
    // The off route takes each PR of acme, so the bot of the second route gets nothing.
    config([route("ACME/*", "Off", on: false), route("acme/api", "Hidden"), route("acme-labs/*", "Reviewer")]),
    config([route("acme/*", "Off", on: false)]),
    config([route("acme/*", "None", [])]),
    config([route("acme/*", "None", []), labs]),
    config([]),
    config([acme], command: []),
]

/// What the real rules do with an event: why no bot gets it, or nil.
private func stop(_ kind: EventKind, _ p: PullRequest, _ c: ConfigFields) -> String? {
    if c.events.recipient(repo: p.repo, base: p.base, kind: kind) != nil { return nil }
    guard let route = c.events.route(repo: p.repo, base: p.base) else { return c.events.routes.allSatisfy(\.isOwner) ? "other owner" : "other repo or base" }
    return route.enabled ? "event not picked" : "owner off"
}

@Test(arguments: eventConfigs) func tellNamesTheBotsAndTheStopsOfThePass(_ c: ConfigFields) {
    let rule = WorkflowRule(c, orca: .running)
    var stops: Set<String> = [], told: Set<String> = []
    for repo in ["acme/api", "acme/web", "acme-labs/site", "hubot/tools"] {
        for p in ["dev", "main"].flatMap({ prVariants(repo, base: $0, labels: []) }) {
            for kind in EventKind.routable {
                let changes = kind == .blocked ? Events.changes(prs: [p], merges: [], config: c, at: .distantPast)
                    : Events.changes(prs: [], merges: [(p, error: kind == .merged ? nil : "no")], config: c, at: .distantPast)
                for case .queue(let notice, _) in changes { told.insert(Orca.name(of: notice.recipient)) }
                if let s = stop(kind, p, c) { stops.insert(s) }
            }
        }
    }
    #expect(Set(rule.lines.filter { !$0.way.isOff }.map(\.way.title)) == told)
    #expect((rule.nothing != nil) == told.isEmpty && rule.when.part.isOff == told.isEmpty && rule.tell.part.isOff == told.isEmpty)
    guard !told.isEmpty else { return }
    #expect(Set(rule.tell.outcomes[0].reasons) == stops)
}

private func notice(_ repo: String, tries: Int = 0, sent: Bool = false) -> EventNotice {
    guard case .queue(let payload, let state)? = Events.changes(prs: [], merges: [(samplePR(repo), nil)], config: config([route("\(repo.prefix { $0 != "/" })/*")]), at: .now).first else { fatalError() }
    return EventNotice(repo: repo, number: 7, state: state, payload: payload, tries: tries, at: .now, error: tries > 0 ? "no" : nil, sentAt: sent ? .now : nil)
}

@Test func theWayOfEachLineFollowsOrcaTheLastTryAndTheRoute() {
    let routes = [acme, route("acme/api", "Hidden"), labs, noa, route("hubot/*", [])]
    func ways(_ orca: Orca.State?, _ notices: [EventNotice] = [], tests: [String: RouteStatus] = [:], command: [String] = Orca.command) -> [String] {
        WorkflowRule(config(routes, command: command), orca: orca, notices: notices, tests: tests).lines.map { $0.way.isOff ? "off" : "\($0.way.role)" }
    }
    #expect(ways(.running, [notice("acme/web", sent: true)]) == ["done", "off", "done", "off", "off"])
    #expect(ways(.running, [notice("acme/web", tries: 1)]) == ["failed", "off", "done", "off", "off"])
    #expect(ways(.running, tests: [WorkflowModel.key(labs): .test(at: .now, error: "no")]) == ["done", "off", "failed", "off", "off"])
    for orca in [Orca.State.notRunning, .notInstalled] {
        #expect(ways(orca, [notice("acme/web", tries: Events.maxTries)]) == ["waits", "off", "waits", "off", "off"])
    }
    // Another program waits for no Orca, and with no command nothing goes.
    #expect(ways(nil, command: ["/bin/cat"]) == ["done", "off", "done", "off", "off"])
    #expect(Set(ways(.running, command: [])) == ["off"])
    #expect(WorkflowRule(config(routes)).lines.map(\.isHidden) == [false, true, false, false, false])
    #expect(WorkflowRule(config([labs, labs])).lines.map(\.isHidden) == [false, true])
    #expect(WorkflowRule(config(routes)).tell.outcomes.map(\.part.title) == ["No notice", "Waits", "Not sent"])
    #expect(WorkflowRule(config(routes, command: ["/bin/cat"])).tell.outcomes.map(\.part.title) == ["No notice", "Not sent"])
}

@MainActor private func pixels(_ page: Hosted, _ frame: NSRect, _ isColor: (NSColor) -> Bool) throws -> Int {
    let view = page.window.contentView!, bounds = view.convert(page.window.convertFromScreen(frame), from: nil)
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
    view.cacheDisplay(in: bounds, to: image)
    return (0..<image.pixelsWide).reduce(0) { n, x in
        n + (0..<image.pixelsHigh).count { y in image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { $0.alphaComponent > 0.5 && isColor($0) } ?? false }
    }
}

@MainActor @Test func theArrowToAnOwnerHasTheColourOfItsWay() throws {
    func green(_ c: NSColor) -> Bool { c.greenComponent > c.redComponent + 0.2 && c.greenComponent > c.blueComponent + 0.2 }
    func yellow(_ c: NSColor) -> Bool { c.redComponent > c.blueComponent + 0.4 && c.greenComponent > c.blueComponent + 0.3 }
    for orca in [Orca.State.running, .notRunning] {
        let page = try Hosted([acme, noa], orca: orca)
        defer { page.close() }
        func arrow(_ owner: String, _ isColor: (NSColor) -> Bool) throws -> Int {
            let control = try page.control("Send notices for \(owner)", "AXCheckBox").frame
            // The names are 98 pt wide and end 8 pt before the controls; the arrow comes from the line at the left.
            return try pixels(page, NSRect(x: control.minX - 180, y: control.midY - 8, width: 60, height: 16), isColor)
        }
        #expect(try arrow("acme", orca == .running ? green : yellow) > 50)
        #expect(try arrow("noa-lind", green) == 0 && arrow("noa-lind", yellow) == 0)
    }
}
