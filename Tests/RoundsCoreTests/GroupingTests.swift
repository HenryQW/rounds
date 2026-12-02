import Foundation
import Testing
@testable import RoundsCore

private func row(_ id: String, _ group: StatusGroup?, activity: Double, since: Double = 0, title: String = "S", cwd: String = "/Users/test/proj", branch: String? = nil,
                 parent: String? = nil, fork: Bool = false, state: SessionState = .finished, focused: Double? = nil) -> SessionRow {
    var d: [String: Any] = ["sessionId": id, "cliSessionId": id, "cwd": cwd, "title": title, "isArchived": false,
                            "lastActivityAt": Int64(activity * 1000)]
    if let branch { d["branch"] = branch }
    if let focused { d["lastFocusedAt"] = Int64(focused * 1000) }
    if let parent { d["spawnedFrom"] = ["sessionId": parent, "title": "\(title) (side)", "userFork": fork] }
    let s = try! DesktopSession(json: JSONSerialization.data(withJSONObject: d))
    return SessionRow(session: s, status: SessionStatus(state, since: Date(timeIntervalSince1970: since), group: group))
}

@Test func sortOrderPerGroup() {
    let g = group([
        row("n1", .yourTurn, activity: 9, since: 300), row("n2", .yourTurn, activity: 1, since: 100),
        row("r1", .running, activity: 1), row("r2", .running, activity: 5),
        row("i1", .quiet, activity: 2), row("i2", .quiet, activity: 7),
    ], query: "")
    #expect(g.yourTurn.map(\.id) == ["n2", "n1"])
    #expect(g.running.map(\.id) == ["r2", "r1"])
    #expect(g.quiet.map(\.id) == ["i2", "i1"])
    #expect(g.yourTurn.count == 2)
}

private let now = Date(timeIntervalSince1970: 3600)

/// Last Call (spec 3.2) holds what needs the user: every wait (Needs input, Failed) until the agent goes on, and every
/// result until the user opens it. The pill shows its count; only an unseen wait makes it ring.
@Test func lastCallHoldsWaitsAndUnreadResults() {
    let rows = [row("r", nil, activity: 1, state: .ready), row("n", nil, activity: 2, state: .needsInput),
                row("f", nil, activity: 3, state: .finished), row("o", nil, activity: 4, state: .offline)]
    let g = group(rows, query: "", rule: LastCallRule(), now: now)
    #expect(g.yourTurn.map(\.id).sorted() == ["f", "n", "r"] && g.quiet.map(\.id) == ["o"])
    #expect(g.lastCallCount == 3 && g.waitCount == 1 && g.unseenWaitCount == 1)
    var marks = SessionMarks()
    for id in ["r", "n", "f"] { marks.markSeen(id, at: Date(timeIntervalSince1970: 1)) }
    let read = group(rows, query: "", marks: marks, rule: LastCallRule(), now: now)
    #expect(read.yourTurn.map(\.id) == ["n"] && read.quiet.map(\.id).sorted() == ["f", "o", "r"])
    #expect(read.lastCallCount == 1 && read.waitCount == 1 && read.unseenWaitCount == 0)
}

/// Older comes from the Aged time (Settings > Filters), not from the classifier; a waiting row never ages.
@Test func agedTimeMakesOlder() {
    let rows = [row("f", nil, activity: 0, state: .finished), row("n", nil, activity: 0, state: .needsInput)]
    var rule = LastCallRule()
    rule.agedHours = 2
    #expect(group(rows, query: "", includeOlder: true, rule: rule, now: now).older.isEmpty)
    rule.agedHours = 1
    let g = group(rows, query: "", includeOlder: true, rule: rule, now: now.addingTimeInterval(1))
    #expect(g.older.map(\.id) == ["f"] && g.yourTurn.map(\.id) == ["n"])
}

/// A failure turns the pill red, over orange (spec 5.7), until it goes on; opening it only stops the ringing.
@Test func failedCountsApart() {
    let rows = [row("x", nil, activity: 1, state: .failed), row("n", nil, activity: 2, state: .needsInput)]
    let g = group(rows, query: "", rule: LastCallRule(), now: now)
    #expect(g.failedCount == 1 && g.unseenWaitCount == 2)
    var marks = SessionMarks()
    marks.markSeen("x", at: Date(timeIntervalSince1970: 1))
    let opened = group(rows, query: "", marks: marks, rule: LastCallRule(), now: now)
    #expect(opened.failedCount == 1 && opened.unseenWaitCount == 1 && opened.lastCallCount == 2)
}

private func thread(_ id: String, _ state: SessionState, parent: String? = nil) -> SessionRow {
    SessionRow(thread: CodexThread(id: id, title: id, cwd: "/p", branch: nil, updatedAt: Date(timeIntervalSince1970: 1), rolloutPath: "",
                                   parentId: parent), status: SessionStatus(state, since: .distantPast))
}

/// A subagent never alerts: the agent that started it handles its result and asks the user itself. A waiting one keeps
/// its parent Running, since the parent's work goes on.
@Test func subAgentNeverAlerts() {
    let rows = [thread("main", .working), thread("a", .needsInput, parent: "main"), thread("b", .ready, parent: "main"),
                thread("c", .failed, parent: "main")]
    let g = group(rows, query: "", rule: LastCallRule(), now: Date(timeIntervalSince1970: 2))
    #expect(g.yourTurn.isEmpty && g.lastCallCount == 0)
    #expect(g.running.map(\.id) == ["codex:main"] && g.running[0].children.count == 3)
    // Count subagents (Settings > Filters): they alert like other sessions.
    var rule = LastCallRule()
    rule.subAgents = true
    #expect(group(rows, query: "", rule: rule, now: Date(timeIntervalSince1970: 2)).lastCallCount == 3)
}

/// A session whose subagent still works is not done: it waits for the subagent (Background), out of Last Call.
@Test func subAgentAtWorkKeepsItsParentRunning() {
    let rows = [thread("main", .finished), thread("a", .working, parent: "main"), thread("b", .ready, parent: "main")]
    let g = group(rows, query: "", rule: LastCallRule(), now: Date(timeIntervalSince1970: 2))
    #expect(g.lastCallCount == 0 && g.running.map(\.id) == ["codex:main"])
    #expect(g.running[0].status.state == .background && g.running[0].status.detail == "1 subagent")
    // When the subagents are done, the parent's result is in Last Call again.
    let done = group([thread("main", .finished), thread("a", .ready, parent: "main")], query: "", rule: LastCallRule(), now: Date(timeIntervalSince1970: 2))
    #expect(done.yourTurn.map(\.id) == ["codex:main"] && done.yourTurn[0].status.state == .finished)
}

/// A Bouncer mode Bartender (spec 2.1) is a subagent of its Bouncer: the user never opens it, so it never alerts, also
/// with a `!`, and one at work makes the Bouncer's result Background. Another side session, even one named like a
/// Bartender, is the user's own work and alerts.
@Test func bartenderIsASubagent() {
    let now = Date(timeIntervalSince1970: 4)
    let pool = [row("b", nil, activity: 3, title: "Bouncer"),
                row("t1", nil, activity: 2, title: "[Dev] 🍸 MIDI-1 repo", parent: "b", state: .working),
                row("t2", nil, activity: 1, title: "!🔧 [bouncer-types] [Spec] Bartender types", parent: "b", state: .ready)]
    let g = group(pool, query: "", rule: LastCallRule(), now: now)
    #expect(g.lastCallCount == 0 && g.running.map(\.id) == ["b"] && g.running[0].children.count == 2)
    #expect(g.running[0].status.state == .background && g.running[0].status.detail == "1 subagent")
    let side = [row("b", nil, activity: 3, title: "Bouncer", state: .working),
                row("s", nil, activity: 2, title: "Bouncer Test Bartender", parent: "b", state: .ready)]
    #expect(group(side, query: "", rule: LastCallRule(), now: now).lastCallCount == 1)
}

@Test func bartenderPoolCountsOnceAndOpensItsOwner() throws {
    let owner = row("b", nil, activity: 2, title: "🚪 Bouncer repo", state: .working)
    let failed = row("a", nil, activity: 3, title: "!🍸 [ONE-1] [Dev] Fix build", parent: "b", state: .failed)
    let asking = row("s", nil, activity: 3, title: "!🔧 [lint] [Dev] Check lint", parent: "b", state: .needsInput)
    let idle = row("c", nil, activity: 2, title: "🧹 [Idle] repo", parent: "b", state: .offline)
    let fork = row("f", nil, activity: 3, title: asking.title, parent: "b", fork: true, state: .working)
    let rows = [owner, failed, asking, idle, fork]
    var rule = LastCallRule()
    rule.subAgents = true
    var marks = SessionMarks()
    marks.markSeen(failed.id, at: now)
    let groups = group(rows, query: "", marks: marks, rule: rule, now: now)
    #expect(groups.lastCallCount == 1 && groups.waitCount == 1 && groups.failedCount == 1 && groups.unseenWaitCount == 1)
    #expect(groups.countedSessions.filter { $0.countedGroup == .running }.map(\.id) == [fork.id])
    let pool = try #require(projectSections(groups, filter: .yourTurn) { $0 }.first?.rows.first)
    #expect(pool.id == owner.id && pool.hasBartenders && !pool.isContext)
    #expect(Set(pool.children.map(\.openId)) == [owner.id] && pool.children.count == 3)
    #expect(fork.openId == fork.id)
    marks.markSeen(asking.openId, at: now)
    #expect(group(rows, query: "", marks: marks, rule: rule, now: now).unseenWaitCount == 0)
    let focusedOwner = row("b", nil, activity: 3, title: owner.title, state: .working, focused: 3)
    #expect(group([focusedOwner, failed, asking], query: "", rule: rule, now: now).unseenWaitCount == 0)
    let idleMatch = group(rows, query: "Idle", rule: rule, now: now)
    let match = try #require(projectSections(idleMatch, filter: .yourTurn) { $0 }.first?.rows.first)
    #expect(match.id == owner.id && match.children.map(\.id) == [idle.id])
    let search = group(rows, query: "lint", rule: rule, now: now)
    #expect(search.yourTurn.first?.id == owner.id && search.yourTurn.first?.children.contains(asking) == true)
}

@Test func bartenderKeepsItsAgedOwnerAndNeverBecomesATopLevelRow() {
    let owner = row("b", nil, activity: 0, title: "🚪 Bouncer repo", parent: "outer", state: .offline)
    let child = row("t", nil, activity: 0, title: "[Dev] 🍸 ONE-1 repo", parent: "b", state: .working)
    let outer = row("outer", nil, activity: 0, state: .working)
    let later = now.addingTimeInterval(86400)
    let groups = group([owner, child, outer], query: "", rule: LastCallRule(), now: later)
    #expect(groups.running.first { $0.id == owner.id }?.children.map(\.id) == [child.id])
    #expect(groups.countedSessions.filter { $0.countedGroup == .running }.count == 2)
    #expect(group([child], query: "", rule: LastCallRule(), now: later).all.isEmpty)
    var marks = SessionMarks()
    marks.hide(owner.id)
    let fork = row("fork", nil, activity: 1, parent: child.id, fork: true, state: .needsInput)
    #expect(group([owner, child, fork], query: "", marks: marks, rule: LastCallRule(), now: later).yourTurn.map(\.id) == [fork.id])
}

@Test func olderOnlyWhenSearching() {
    let rows = [row("o1", .older, activity: 1, title: "Old thing"), row("i1", .quiet, activity: 2, title: "New thing")]
    #expect(group(rows, query: "").older.isEmpty)
    #expect(group(rows, query: "old").older.map(\.id) == ["o1"])
    #expect(group(rows, query: "old").quiet.isEmpty)
}

@Test func searchMatchesTitleFolderBranch() {
    let rows = [row("a", .quiet, activity: 1, title: "Café plan", cwd: "/x/one"), row("b", .quiet, activity: 2, cwd: "/Users/test/proj"),
                row("c", .quiet, activity: 3, cwd: "/x/other", branch: "feat/ecg")]
    #expect(group(rows, query: "cafe").quiet.map(\.id) == ["a"])
    #expect(group(rows, query: "PROJ").quiet.map(\.id) == ["b"])
    #expect(group(rows, query: "ECG").quiet.map(\.id) == ["c"])
}

@Test func hiddenNeverShown() {
    let g = group([row("h", .hidden, activity: 1, title: "match")], query: "match")
    #expect(g.yourTurn.isEmpty && g.running.isEmpty && g.quiet.isEmpty && g.older.isEmpty)
}

@Test func childThatNeedsInputLiftsItsParent() {
    let rows = [row("p", .quiet, activity: 5, title: "Plan"), row("c", .yourTurn, activity: 4, since: 10, title: "Fix", parent: "p"),
                row("r", .running, activity: 1, cwd: "/x/other", parent: nil)]
    let g = group(rows, query: "")
    #expect(g.yourTurn.map(\.id) == ["p"] && g.yourTurn[0].children.map(\.id) == ["c"])
    #expect(g.quiet.isEmpty && g.running.map(\.id) == ["r"])
    // Counts are of sessions: the child counts in Your Turn, its parent in Quiet.
    #expect(g.sessions.count { $0.status.group == .yourTurn } == 1 && g.sessions.count { $0.status.group == .quiet } == 1)
    #expect(projectSections(g, filter: .all) { $0 }.map(\.id) == ["/Users/test/proj", "/x/other"])
    #expect(projectSections(g, filter: .yourTurn) { $0 }.flatMap(\.rows).map(\.id) == ["p"])
}

@Test func childWithoutAListedParentIsARowOfItsOwn() {
    let parent = row("p", .quiet, activity: 5), child = row("c", .quiet, activity: 4, parent: "p")
    #expect(group([child], query: "").quiet.map(\.id) == ["c"])
    var marks = SessionMarks()
    marks.hide("p")
    #expect(group([parent, child], query: "", marks: marks).quiet.map(\.id) == ["c"])
    marks = SessionMarks()
    marks.markDone("p", at: Date(timeIntervalSince1970: 5))
    #expect(group([parent, child], query: "", marks: marks).quiet.map(\.id) == ["c"])
    // A child marked done leaves its parent.
    marks = SessionMarks()
    marks.markDone("c", at: Date(timeIntervalSince1970: 4))
    let g = group([parent, child], query: "", marks: marks)
    #expect(g.quiet.map(\.id) == ["p"] && g.quiet[0].children.isEmpty)
}

@Test func searchMatchesChildTitles() {
    let rows = [row("p", .quiet, activity: 5, title: "Plan"), row("c1", .quiet, activity: 4, title: "Fix tests", parent: "p"),
                row("c2", .quiet, activity: 3, title: "Read docs", parent: "p")]
    let byChild = group(rows, query: "fix")
    #expect(byChild.quiet.map(\.id) == ["p"] && byChild.quiet[0].children.map(\.id) == ["c1"])
    let byParent = group(rows, query: "plan")
    #expect(byParent.quiet.map(\.id) == ["p"] && byParent.quiet[0].children.map(\.id) == ["c1", "c2"])
}

@Test func grandchildJoinsItsRootSession() {
    let rows = [row("p", .quiet, activity: 5), row("c", .quiet, activity: 4, parent: "p"), row("g", .quiet, activity: 3, parent: "c")]
    let g = group(rows, query: "")
    #expect(g.quiet.map(\.id) == ["p"] && g.quiet[0].children.map(\.id) == ["c", "g"])
}

/// A side session or fork that kept its parent's title shows as "Fork", or as the title it was started with.
@Test func childWithItsParentsTitleGetsItsOwnName() {
    let rows = [row("p", .quiet, activity: 5, title: "Plan"), row("f", .quiet, activity: 4, title: "Plan", parent: "p", fork: true),
                row("s", .quiet, activity: 3, title: "Plan", parent: "p"), row("o", .quiet, activity: 2, title: "Other", parent: "p")]
    #expect(group(rows, query: "").quiet[0].children.map(\.title) == ["Fork", "Plan (side)", "Other"])
}

/// A child in its parent's folder is direct; one in another folder (a worktree) is isolated.
@Test func childInAnotherFolderIsIsolated() {
    let rows = [row("p", .quiet, activity: 5), row("d", .quiet, activity: 4, cwd: "/Users/test/proj/", parent: "p"),
                row("i", .quiet, activity: 3, cwd: "/Users/test/.worktrees/green-harbor", parent: "p")]
    #expect(group(rows, query: "").quiet[0].children.map(\.isIsolated) == [false, true])
}

private func ticket(_ id: String, title: String? = nil) -> Ticket {
    Ticket(url: URL(string: "https://linear.app/t/issue/\(id)")!, identifier: id, service: .linear, title: title)
}

/// A child shows only the tickets its parent does not already show; the parent keeps all of its own.
@Test func childDropsTicketsOfItsParent() {
    var p = row("p", .quiet, activity: 5), c = row("c", .quiet, activity: 4, parent: "p")
    p.tickets = [ticket("BBQ-1")]
    c.tickets = [ticket("BBQ-1"), ticket("BBQ-2")]
    let top = group([p, c], query: "").quiet[0]
    #expect(top.tickets.map(\.identifier) == ["BBQ-1"] && top.children[0].tickets.map(\.identifier) == ["BBQ-2"])
    p.tickets = []
    #expect(group([p, c], query: "").quiet[0].children[0].tickets.map(\.identifier) == ["BBQ-1", "BBQ-2"])
}

/// A grandchild, which shows under the root, drops the tickets of its own parent and of the root.
@Test func grandchildDropsTicketsOfItsOwnParent() {
    var p = row("p", .quiet, activity: 5), c = row("c", .quiet, activity: 4, parent: "p"), g = row("g", .quiet, activity: 3, parent: "c")
    p.tickets = [ticket("BBQ-1")]
    c.tickets = [ticket("BBQ-1"), ticket("BBQ-2")]
    g.tickets = [ticket("BBQ-1"), ticket("BBQ-2"), ticket("BBQ-3")]
    let children = group([p, c, g], query: "").quiet[0].children
    #expect(children.map(\.id) == ["c", "g"] && children.map { $0.tickets.map(\.identifier) } == [["BBQ-2"], ["BBQ-3"]])
    // A parent without the root's ticket: the grandchild still drops the root's, as it shows under the root.
    c.tickets = [ticket("BBQ-2")]
    #expect(group([p, c, g], query: "").quiet[0].children.map { $0.tickets.map(\.identifier) } == [["BBQ-2"], ["BBQ-3"]])
}

/// A search that matches only a child's ticket shows the parent with that child.
@Test func searchFindsAChildByItsTicket() {
    var c = row("c", .quiet, activity: 4, title: "Beta", parent: "p")
    c.tickets = [ticket("BBQ-7")]
    let rows = [row("p", .quiet, activity: 5, title: "Alpha"), c, row("d", .quiet, activity: 3, title: "Gamma", parent: "p")]
    let top = group(rows, query: "bbq-7").quiet
    #expect(top.map(\.id) == ["p"] && top.first?.children.map(\.id) == ["c"])
}

/// Search finds a row by the identifier or the title of its tickets.
@Test func searchMatchesTickets() {
    var t = row("t", .quiet, activity: 5, title: "Alpha")
    t.tickets = [ticket("BBQ-12", title: "Fix the Café login")]
    let rows = [t, row("o", .quiet, activity: 4, title: "Other")]
    #expect(group(rows, query: "bbq-12").quiet.map(\.id) == ["t"])
    #expect(group(rows, query: "cafe LOGIN").quiet.map(\.id) == ["t"])
    #expect(group(rows, query: "zzz").quiet.isEmpty)
}
