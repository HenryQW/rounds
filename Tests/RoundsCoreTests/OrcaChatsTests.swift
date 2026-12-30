import Foundation
import Testing
@testable import RoundsCore

private let now = Date(timeIntervalSince1970: 100_000)
private func ms(_ secondsAgo: Double) -> Double { (now.timeIntervalSince1970 - secondsAgo) * 1000 }
private func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }

private func json(_ result: [String: Any], ok: Bool = true) -> Data {
    try! JSONSerialization.data(withJSONObject: ["ok": ok, "result": result])
}

/// The shape of a real reply (Orca 1.4.319): in a bot home `conversationName` is always the name of the bot, `activity`
/// has the title, and a chat that Orca does not list has none.
private func agent(_ id: String, _ state: String = "done", outcome: String? = "success", unread: Bool? = true, listed: Bool = true,
                   title: String? = nil, ago seconds: Double = 60, with more: [String: Any] = [:]) -> [String: Any] {
    var activity: [String: Any] = ["listed": listed]
    activity["unread"] = unread
    if listed { activity["title"] = title ?? "Chat \(id)" }
    var main: [String: Any] = [:]
    main["outcome"] = outcome
    return ["orcaSessionId": id, "parentPaneKey": NSNull(), "conversationName": "Scout", "displayName": NSNull(), "state": state, "mainAgent": main,
            "stateStartedAt": ms(seconds), "activity": activity, "prompt": "secret prompt", "lastAssistantMessage": "secret reply"]
        .merging(more) { $1 }
}

private func home(_ agents: [[String: Any]], bot: String = "Scout", with more: [String: Any] = [:]) -> [String: Any] {
    ["hostId": "local", "botHome": true, "bot": bot, "worktreeId": "folder:\(bot)", "path": "/Users/demo/Bots/\(bot)", "agents": agents].merging(more) { $1 }
}

private func worker(_ id: String, _ state: String = "working", parent: String = "pane:main", ago seconds: Double = 60, with more: [String: Any] = [:]) -> [String: Any] {
    agent(id, state, listed: false, ago: seconds, with: ["paneKey": "pane:\(id)", "parentPaneKey": parent, "taskTitle": " Task \(id) "].merging(more) { $1 })
}

private func workspace(_ agents: [[String: Any]], with more: [String: Any] = [:]) -> [String: Any] {
    ["hostId": "local", "botHome": false, "worktreeId": "repo::/Users/demo/Work/fern", "path": "/Users/demo/Work/fern", "agents": agents].merging(more) { $1 }
}

private func mainChat(_ state: String = "done", with more: [String: Any] = [:]) -> [String: Any] {
    agent("main", state, with: ["paneKey": "pane:main"].merging(more) { $1 })
}

private func homes(_ worktrees: [String: Any]...) throws -> OrcaHomes { try OrcaHomes(json: json(["worktrees": worktrees, "truncated": false])) }

private func item(_ uid: String, chat: String, title: Any = "Item chat", question: String? = "Which format?", event: String? = nil,
                  snoozed: Date? = nil, active: Double = 30) -> [String: Any] {
    ["uid": uid, "title": "Item \(uid)", "status": "needs_you", "chat": ["id": chat, "title": title],
     "question": question.map { ["eventId": event ?? "event-\(uid)", "text": $0] as Any } ?? NSNull(),
     "snoozedUntil": snoozed.map { $0.timeIntervalSince1970 * 1000 as Any } ?? NSNull(), "lastActivityAt": ms(active)]
}

private func items(_ list: [String: Any]...) throws -> [OrcaItem] { try parseOrcaItems(json(["items": list])) }

private func join(_ homes: OrcaHomes?, _ items: [String: [OrcaItem]] = [:], times: OrcaAskTimes = OrcaAskTimes(), now: Date = now) -> [OrcaChat] {
    joinOrca(homes, items: items, times: times, now: now)
}

// MARK: Which rows

@Test func onlyTheUsersOwnBotChatsAreRows() throws {
    let h = try homes(
        home([agent("own"), agent("pane-child", with: ["parentPaneKey": "tab:1"]),
              agent("activity-child", with: ["activity": ["listed": true, "unread": true, "childOf": "own"]]),
              agent("no-id", with: ["orcaSessionId": NSNull()]),
              agent("unlisted-finished", listed: false), agent("unlisted-waiting", "waiting", listed: false)]),
        ["hostId": "local", "path": "/Users/demo/Projects/atlas", "bot": "Scout", "agents": [agent("git")]],
        home([agent("remote")], with: ["hostId": "server"]))
    #expect(join(h).map(\.id) == ["own", "unlisted-waiting"])
    #expect(join(h)[0] == OrcaChat(id: "own", title: "Chat own", bot: "Scout", cwd: "/Users/demo/Bots/Scout",
                                   signals: OrcaSignals(state: "done", outcome: "success", isUnread: true, since: ago(60))))
}

@Test func aChatWithNoTitleTakesItsItemsTitleThenTheBotsName() throws {
    let h = try homes(home([agent("a", "waiting", listed: false), agent("b", listed: false), agent("c")]))
    #expect(try join(h, ["Scout": items(item("1", chat: "b"), item("2", chat: "c"))]).map(\.title) == ["Scout", "Item chat", "Chat c"])
}

/// Orca titles a chat that has no name yet with its prompt, without the files at its start.
@Test(arguments: ["Compare the two trips", "[Attached file: a.pdf]\n\nCompare the two trips\n"]) func aPromptIsNoTitle(prompt: String) throws {
    let h = try homes(home([agent("a", title: "Compare the two trips", with: ["prompt": prompt])]))
    #expect(join(h).map(\.title) == ["Scout"])
}

@Test func aPartOfAChatTitleFindsItsRow() throws {
    let rows = try join(homes(home([agent("a", title: "Plan the photo import"), agent("b")]))).map(SessionRow.init(orca:))
    #expect(group(rows, query: "PHOTO imp", now: now).sessions.map(\.title) == ["Plan the photo import"])
}

/// A report holds the signals, so no text of the chat may get into them.
@Test(arguments: ["success", nil]) func noTextOfTheChatIsInTheSignals(outcome: String?) throws {
    let signals = try #require(try join(homes(home([agent("a", outcome: outcome, title: "secret title", with: ["conversationName": "secret name"])]))).first).signals
    #expect(signals.outcome == outcome)
    #expect(!String(decoding: try JSONEncoder().encode(signals), as: UTF8.self).contains("secret"))
}

/// `/clear` keeps the id of the chat, so Orca can list the chat before and after it.
@Test(arguments: [false, true]) func afterClearTheNewestEntryOfAChatWins(newestFirst: Bool) throws {
    let entries = [agent("a", ago: 500), agent("a", "working", ago: 20)]
    let rows = try join(homes(home(newestFirst ? entries.reversed() : entries)))
    #expect(rows.map(\.signals.state) == ["working"])
}

// MARK: Workers

@Test func runningWorkersAreSubagentsOfTheirChat() throws {
    let h = try homes(workspace([worker("a"), worker("b", "waiting"), worker("done", "done")]),
                      home([mainChat(), worker("c", "blocked", with: ["taskTitle": NSNull()])]))
    let chats = join(h)
    #expect(chats.map(\.id) == ["a", "b", "c", "main"])
    #expect(chats.map(\.title) == ["Task a", "Task b", "Scout", "Chat main"])
    #expect(chats.map(\.worktreeId) == ["repo::/Users/demo/Work/fern", "repo::/Users/demo/Work/fern", nil, nil])
    #expect(chats.map(\.cwd) == ["/Users/demo/Work/fern", "/Users/demo/Work/fern", "/Users/demo/Bots/Scout", "/Users/demo/Bots/Scout"])
    #expect(Set(chats.map(\.bot)) == ["Scout"])
    let row = try #require(grouped(chats).running.first)
    #expect(row.id == "orca:main" && Set(row.children.map(\.id)) == ["orca:a", "orca:b", "orca:c"] && row.children.allSatisfy(\.isSubAgent))
    // As for each agent, only the subagents that work count.
    #expect(row.status.label == SessionStatus(.background, "1 subagent", since: ago(60)).label)
}

@Test func aFinishedChatWithTwoWorkersAtWorkIsBackground() throws {
    let g = try grouped(join(homes(home([mainChat()]), workspace([worker("a"), worker("b")]))))
    #expect(g.running.map(\.status.state) == [.background] && g.running.map(\.status.detail) == ["2 subagents"])
}

@Test func aWaitingWorkerDoesNotLiftItsChatIntoLastCall() throws {
    let g = try grouped(join(homes(home([mainChat("working")]), workspace([worker("a", "waiting")]))))
    #expect(g.yourTurn.isEmpty && g.running.flatMap(\.children).map(\.status.state) == [.needsInput])
    #expect((g.lastCallCount, g.unseenWaitCount) == (0, 0))
}

@Test func onlyADirectWorkerOfABotChatIsARow() throws {
    let h = try homes(home([mainChat()]),
                      workspace([worker("a"), worker("of-worker", parent: "pane:a"), worker("of-unknown", parent: "pane:gone")]),
                      workspace([worker("remote")], with: ["hostId": "server"]))
    #expect(join(h).map(\.id) == ["a", "main"])
}

/// Orca stops listing a finished chat that the user cleared from its list, also while its workers run.
@Test(arguments: ["success", "failure", "cancellation"], ["working", "waiting", "blocked"])
func anUnlistedChatShowsWhileItsWorkerRuns(outcome: String, state: String) throws {
    let main = agent("main", outcome: outcome, listed: false, with: ["paneKey": "pane:main"])
    let chats = try join(homes(home([main]), workspace([worker("a", state)])))
    let g = grouped(chats)
    #expect(g.sessions.map(\.id) == ["orca:main", "orca:a"] && g.running.map(\.id) == ["orca:main"])
    #expect(g.running.map(\.status.state) == [state == "working" ? .background : .finished])
    #expect((g.lastCallCount, g.waitCount, g.unseenWaitCount) == (0, 0, 0))
    var hidden = SessionMarks(), done = SessionMarks()
    hidden.hide("orca:main")
    done.markDone("orca:main", at: now)
    #expect(grouped(chats, marks: hidden).sessions.isEmpty && grouped(chats, marks: done).sessions.isEmpty)
}

@Test(arguments: ["success", "failure"]) func anUnlistedChatGoesWithItsLastWorkerAndNeverAlerts(outcome: String) throws {
    var sounds = PushQueue()
    func poll(_ states: String...) throws -> [String] {
        let main = agent("main", outcome: outcome, listed: false, with: ["paneKey": "pane:main"])
        let g = try grouped(join(homes(home([main]), workspace(states.enumerated().map { worker("w\($0)", $1) }))))
        #expect((g.lastCallCount, g.unseenWaitCount) == (0, 0))
        #expect(sounds.check(g.sessions, states: [.needsInput, .failed, .ready, .finished], idle: 0, awayMinutes: 0).isEmpty)
        return g.all.map(\.id)
    }
    #expect(try poll().isEmpty)
    #expect(try Set(poll("working", "working")) == ["orca:main", "orca:w0", "orca:w1"])
    #expect(try poll("done", "working") == ["orca:main", "orca:w1"])
    #expect(try poll("done", "done").isEmpty)
}

@Test func aWorkerWithAnItemIsOneRowThatAlerts() throws {
    let h = try homes(home([mainChat()]), workspace([worker("a", "waiting")]))
    let chats = try join(h, ["Scout": items(item("1", chat: "a"))])
    #expect(chats.map(\.id) == ["a", "main"] && chats.map(\.parentId) == [nil, nil])
    #expect(chats[0].worktreeId == "repo::/Users/demo/Work/fern")
    let g = grouped(chats)
    #expect(g.yourTurn.map(\.id) == ["orca:a"] && g.yourTurn.map(\.status.state) == [.needsInput])
    #expect((g.lastCallCount, g.unseenWaitCount) == (1, 1))
    // A snoozed Item asks nothing now.
    #expect(try join(h, ["Scout": items(item("1", chat: "a", snoozed: now.addingTimeInterval(100)))]).map(\.parentId) == ["main", nil])
}

@Test func aWorkerOfAHiddenChatIsNoRow() throws {
    var marks = SessionMarks()
    marks.hide("orca:main")
    let g = try grouped(join(homes(home([mainChat()]), workspace([worker("a")]))), marks: marks)
    #expect(g.sessions.isEmpty)
}

@Test(arguments: [false, true]) func theNewestEntryOfAWorkerWins(newestFirst: Bool) throws {
    let entries = [worker("a", ago: 500), worker("a", "done", ago: 20)]
    #expect(try join(homes(home([mainChat()]), workspace(newestFirst ? entries.reversed() : entries))).map(\.id) == ["main"])
}

/// `/clear` gives the chat a new pane entry; its workers can still name the old one.
@Test func aWorkerFromBeforeClearStaysUnderItsChat() throws {
    let cleared = agent("main", ago: 10, with: ["paneKey": "pane:new"])
    #expect(try join(homes(home([cleared, mainChat()]), workspace([worker("a")]))).map(\.parentId) == ["main", nil])
}

@Test(arguments: ["stateStartedAt", "path", "worktreeId"]) func aWorkerThatLacksAFieldDropsOnlyItself(field: String) throws {
    func reply(_ w: [String: Any]) throws -> [String] {
        let more: [String: Any] = field == "stateStartedAt" ? [:] : [field: NSNull()]
        let w = field == "stateStartedAt" ? w.merging([field: NSNull()]) { $1 } : w
        return try join(homes(home([mainChat()]), workspace([w], with: more), workspace([worker("good")]))).map(\.id)
    }
    #expect(try reply(worker("a")) == ["good", "main"])
}

@Test func aWorkerInTheHomeOfAnotherBotTakesThatBot() throws {
    let h = try homes(home([mainChat()]), home([worker("a", with: ["taskTitle": NSNull()])], bot: "Maple"))
    #expect(join(h).map(\.bot) == ["Maple", "Scout"] && join(h).map(\.title) == ["Maple", "Chat main"])
    #expect(join(h).map(\.parentId) == ["main", nil])
}

@Test func aWaitingWorkerKeepsItsAgedChatInTheList() throws {
    let aged = LastCallRule().agedAfter + 60
    let chats = try join(homes(home([mainChat(with: ["stateStartedAt": ms(aged)])]), workspace([worker("a", "waiting")])))
    let g = grouped(chats)
    #expect(g.running.map(\.id) == ["orca:main"] && g.running.flatMap(\.children).map(\.id) == ["orca:a"])
    #expect(g.older.isEmpty && g.lastCallCount == 0)
    var marks = SessionMarks()
    marks.hide("orca:main")
    #expect(grouped(chats, marks: marks).sessions.isEmpty)
}

// MARK: States

@Test(arguments: [
    ("waiting", nil, true, SessionState.needsInput, "Question"), ("blocked", nil, true, .needsInput, "Permission or question"),
    ("working", nil, true, .working, ""), ("done", "failure", true, .failed, ""), ("done", "cancellation", true, .stopped, ""),
    ("done", "success", true, .ready, ""), ("done", "success", false, .finished, ""),
    ("done", "superseded", true, .finished, ""), ("done", nil, true, .finished, ""), ("done", "success", nil, .finished, ""), ("new-state", nil, true, .finished, ""),
] as [(String, String?, Bool?, SessionState, String)])
func orcaStates(state: String, outcome: String?, unread: Bool?, expected: SessionState, detail: String) throws {
    let status = try #require(join(homes(home([agent("a", state, outcome: outcome, unread: unread)]))).first).status
    #expect(status == SessionStatus(expected, detail, since: ago(60)))
}

@Test func aMonitorIsBackground() throws {
    #expect(try join(homes(home([agent("a", "working", with: ["workingMode": "monitoring"])])))[0].status.state == .background)
}

// MARK: Items

@Test func anItemMakesItsFinishedChatWait() throws {
    let rows = try join(homes(home([agent("a", listed: false)])), ["Scout": items(item("1", chat: "a", question: "Which\n format?"))])
    #expect(rows.map(\.status) == [SessionStatus(.needsInput, "Which format?", since: ago(30))])
}

@Test func aPromptInTheChatWinsOverItsItem() throws {
    let rows = try join(homes(home([agent("a", "blocked")])), ["Scout": items(item("1", chat: "a"))])
    #expect(rows.map(\.status) == [SessionStatus(.needsInput, "Permission or question", since: ago(60))])
}

@Test func aLongQuestionIsCutSoTheRowCanNameTheBot() throws {
    let ask = try #require(join(nil, ["Scout": items(item("1", chat: "a", question: String(repeating: "word ", count: 400)))]).first?.ask)
    #expect(ask.count == 60 && ask.hasSuffix("…"))
}

@Test func anItemWithNoChatRowMakesARow() throws {
    let list = try ["Scout": items(item("1", chat: "gone")), "Maple": items(item("2", chat: "untitled", title: NSNull(), question: nil))]
    let rows = try join(homes(home([])), list)
    #expect(rows == [
        OrcaChat(id: "gone", title: "Item chat", bot: "Scout", cwd: "/Users/demo/Bots/Scout", signals: OrcaSignals(state: nil, items: 1, since: ago(30)), ask: "Which format?"),
        // No home folder is known for this bot, and the Item has no question.
        OrcaChat(id: "untitled", title: "Maple", bot: "Maple", cwd: "Maple", signals: OrcaSignals(state: nil, items: 1, since: ago(30)), ask: "Item 2"),
    ])
    #expect(join(nil, list).map(\.cwd) == ["Scout", "Maple"])
}

/// An Item is an explicit question to the user; without one the same chats never show.
@Test func anItemOfAWorkerOrOutsideABotHomeMakesARow() throws {
    let chats = try homes(home([agent("child", "waiting", with: ["parentPaneKey": "p:1"]), agent("side", with: ["activity": ["listed": true, "childOf": "x"]])]),
                          home([agent("git", "waiting")], with: ["botHome": false]))
    #expect(join(chats).isEmpty)
    let list = try ["Scout": items(item("1", chat: "child"), item("2", chat: "side"), item("3", chat: "git"))]
    #expect(join(chats, list).map(\.id) == ["child", "git", "side"])
}

@Test func anItemOfAnotherBotOpensWithTheBotOfTheChat() throws {
    #expect(try join(homes(home([agent("a")])), ["Maple": items(item("1", chat: "a"))]).map(\.bot) == ["Scout"])
}

@Test func twoItemsInOneChatAreOneRowWithTheNewestTime() throws {
    let rows = try join(homes(home([agent("a")])), ["Scout": items(item("1", chat: "a", active: 40), item("2", chat: "a", active: 10))])
    #expect(rows.map(\.status) == [SessionStatus(.needsInput, "2 questions", since: ago(10))])
}

@Test func aSnoozedItemComesBackWhenTheSnoozeEnds() throws {
    let list = try ["Scout": items(item("1", chat: "a", snoozed: now.addingTimeInterval(100)))]
    #expect(join(nil, list).isEmpty)
    #expect(join(nil, list, now: now.addingTimeInterval(100)).map(\.id) == ["a"])
}

@Test func onlyANewQuestionMovesTheTimeOfAWait() throws {
    var times = OrcaAskTimes()
    func since(_ list: [OrcaItem]) -> Date? {
        times.update(bot: "Scout", list, now: now)
        return join(nil, ["Scout": list], times: times).first?.signals.since
    }
    #expect(try since(items(item("1", chat: "a", event: "q1", active: 50))) == ago(50))
    // A comment moves the last activity only.
    #expect(try since(items(item("1", chat: "a", event: "q1", active: 5))) == ago(50))
    #expect(try since(items(item("1", chat: "a", event: "q2", active: 4))) == ago(4))
    // The Item leaves a good reply, so its time is forgotten; another bot's reply forgets nothing.
    times.update(bot: "Maple", [], now: now)
    #expect(try since(items(item("1", chat: "a", event: "q2", active: 3))) == ago(4))
    times.update(bot: "Scout", [], now: now)
    #expect(try since(items(item("1", chat: "a", event: "q2", active: 2))) == ago(2))
    // With no question the Item itself is the wait.
    #expect(try since(items(item("1", chat: "a", question: nil, active: 2))) == ago(2))
    #expect(try since(items(item("1", chat: "a", question: nil, active: 1))) == ago(2))
}

/// An opened or done question comes back as a new wait when its snooze ends, also when Orca then clears the time.
@Test(arguments: [true, false])
func aQuestionRingsAgainWhenItsSnoozeEnds(cleared: Bool) throws {
    let end = now.addingTimeInterval(100), later = now.addingTimeInterval(110)
    var times = OrcaAskTimes(), marks = SessionMarks()
    times.update(bot: "Scout", try items(item("1", chat: "a", snoozed: end)), now: now)
    let list = try ["Scout": items(item("1", chat: "a", snoozed: cleared ? nil : end))]
    marks.markSeen("orca:a", at: now)
    marks.markDone("orca:a", at: now)
    let g = grouped(join(nil, list, times: times, now: later), marks: marks)
    #expect((g.lastCallCount, g.unseenWaitCount) == (1, 1))
    // The time stays at the next replies.
    times.update(bot: "Scout", list["Scout"]!, now: later)
    #expect(try join(nil, ["Scout": items(item("1", chat: "a"))], times: times, now: later.addingTimeInterval(60)).map(\.signals.since) == [end])
}

// MARK: Bad replies

@Test func aCutListOfItemsThrows() {
    #expect(throws: OrcaReplyError.truncated) { try parseOrcaItems(json(["items": [], "nextCursor": "x"])) }
}


@Test func badRepliesThrow() {
    let good: [String: Any] = ["worktrees": [], "bots": [], "items": []]
    let parsers: [(Data) throws -> Any] = [{ try OrcaHomes(json: $0) }, { try OrcaBots(json: $0) }, parseOrcaItems]
    for parse in parsers {
        #expect(throws: Never.self) { try parse(json(good)) }
        #expect(throws: (any Error).self) { try parse(json(good, ok: false)) }
        #expect(throws: (any Error).self) { try parse(json(good.merging(["truncated": true]) { $1 })) }
        #expect(throws: (any Error).self) { try parse(json([:])) }
        #expect(throws: (any Error).self) { try parse(Data("{".utf8)) }
    }
}

@Test func botListGivesTheNames() throws {
    #expect(try OrcaBots(json: json(["bots": [["name": "Scout", "specialty": "x"], ["name": "Maple", "server": NSNull()]]])).names == [.none: ["Scout", "Maple"]])
}

@Test func aFailedCallLogsItsBotAndTheErrorCodeButNoMessage() {
    let items = ["bot", "item", "list", "--bot=Big Birch", "--status", "needs_you"]
    let refused = Data(#"{"ok":false,"error":{"code":"invalid_argument","message":"private text"}}"#.utf8)
    #expect(orcaFailure(items, exit: 1, reply: refused) == "orca bot item failed for bot Big Birch: exit 1, invalid_argument")
    #expect(orcaFailure(items + ["--environment=mini"], exit: 1, reply: refused) == "orca bot item failed for bot Big Birch on mini: exit 1, invalid_argument")
    #expect(orcaFailure(["bot", "list", "--json"], exit: nil, reply: Data()) == "orca bot list failed: exit -1")
}

@Test func theBotsOfAPairedServerStayApart() throws {
    let list = try OrcaBots(json: json(["bots": [["name": "Scout"], ["name": "Scout", "server": ["name": "mini", "on": "id-1"]],
                                                 // Not enough to call it, and never a bot of this Mac.
                                                 ["name": "Birch", "server": ["name": "old"]]],
                                        "unreachable": [["name": "studio"]]]))
    #expect(list.names == [.none: ["Scout"], OrcaServer(name: "mini", on: "id-1"): ["Scout"]])
    #expect(list.unreachable == ["studio"])
}

@Test func theSameIdsOnTwoServersAreOtherRows() throws {
    let h = try homes(home([mainChat("working")]), workspace([worker("w")]))
    let rows = [nil, OrcaServer(name: "mini", on: "mini"), OrcaServer(name: "studio", on: "studio")].flatMap { server in
        joinOrca(h, items: [:], times: OrcaAskTimes(), now: now, server: server).map(SessionRow.init(orca:))
    }
    #expect(rows.map(\.id) == ["orca:main", "orca:w", "orca@mini:main", "orca@mini:w", "orca@studio:main", "orca@studio:w"])
    // Each worker is under the chat of its own Mac, and a folder there is no folder here.
    let list = group(rows, query: "", marks: SessionMarks(), trackSeen: true, rule: LastCallRule(), now: now).sessions.filter { $0.parentId == nil }
    #expect(Set(list.map { $0.children.map(\.id) }) == [["orca:w"], ["orca@mini:w"], ["orca@studio:w"]])
    #expect(rows[0].cwd == "/Users/demo/Bots/Scout" && rows[2].cwd == "mini:/Users/demo/Bots/Scout")
}

@Test func theGroupOfABotHasTheNameOfTheBotAndTheIdOfItsFolder() throws {
    let path = "/Users/demo/Bots/scout-3ed4fe54-b3aa-4153-9049-a8c8d3e3a355"
    let h = try homes(home([agent("a")], with: ["path": path]))
    var g = GroupedSessions()
    g.quiet = [nil, OrcaServer(name: "mini", on: "mini"), OrcaServer(name: "studio", on: "studio")].flatMap { server in
        joinOrca(h, items: [:], times: OrcaAskTimes(), now: now, server: server).map(SessionRow.init(orca:))
    }
    let sections = projectSections(g, filter: .all) { $0 }
    #expect(sections.map(\.name) == ["scout", "scout", "scout"])
    #expect(Set(sections.map(\.id)) == [path, "mini:" + path, "studio:" + path])
    // A bot home inside a repository is in the group of the repository.
    #expect(projectSections(g, filter: .all) { _ in "/Users/demo/Work/fern" }.map(\.name) == ["fern"])
}

@Test func onlyAFocusedReplyForTheSameChatIsAnOpen() {
    func reply(_ chat: String, focused: Bool = true, ok: Bool = true) -> Data { json(["chatId": chat, "sessionId": "new-session", "focused": focused], ok: ok) }
    #expect(orcaOpened(reply("a"), chatId: "a"))
    #expect(!orcaOpened(reply("b"), chatId: "a"))
    #expect(!orcaOpened(reply("a", focused: false), chatId: "a"))
    #expect(!orcaOpened(reply("a", ok: false), chatId: "a"))
    #expect(!orcaOpened(Data(), chatId: "a"))
}

@Test func onlyAnActivatedReplyForTheSameWorkspaceIsAnOpen() {
    func reply(_ id: String, activated: Bool = true, window: String = "requested", ok: Bool = true) -> Data {
        json(["repoId": "repo", "worktreeId": id, "activated": activated, "hostWindow": window], ok: ok)
    }
    #expect(orcaActivated(reply("w"), worktreeId: "w"))
    #expect(!orcaActivated(reply("other"), worktreeId: "w"))
    #expect(!orcaActivated(reply("w", activated: false), worktreeId: "w"))
    #expect(!orcaActivated(reply("w", window: "none"), worktreeId: "w"))
    #expect(!orcaActivated(reply("w", ok: false), worktreeId: "w"))
}

// MARK: Polling

@Test func aFailingCallBacksOffAndDropsItsValueAfterAMinute() {
    var poll = OrcaPoll<Int>(every: 5)
    func at(_ seconds: Double) -> Date { now.addingTimeInterval(seconds) }
    #expect(poll.isDue(at(0)))
    poll.started(at: at(0))
    poll.succeeded(1, at: at(1))
    #expect(!poll.isDue(at(3)))
    #expect(poll.isDue(at(5)))
    var time = 5.0
    for wait in [10.0, 20, 40, 60, 60] {
        poll.failed(at: at(time))
        #expect(!poll.isDue(at(time + wait - 2)))
        #expect(poll.isDue(at(time + wait)))
        time += wait
    }
    let early = poll.expire(at: at(60))
    #expect(!early)
    #expect(poll.value == 1)
    let dropped = poll.expire(at: at(61))
    #expect(dropped)
    #expect(poll.value == nil)
    poll.succeeded(2, at: at(200))
    #expect(poll.failures == 0)
    // No failure since the last good reply (the Mac slept): the value stays.
    _ = poll.expire(at: at(9_000))
    #expect(poll.value == 2)
}

// MARK: Rows in the list

private func grouped(_ chats: [OrcaChat], marks: SessionMarks = SessionMarks(), trackSeen: Bool = true) -> GroupedSessions {
    group(chats.map(SessionRow.init(orca:)), query: "", marks: marks, trackSeen: trackSeen, rule: LastCallRule(), now: now)
}

@Test func onlyWhatNeedsTheUserCounts() throws {
    let chats = try join(homes(home([agent("question", "waiting"), agent("failure", outcome: "failure"), agent("item"), agent("unread"), agent("stopped", outcome: "cancellation"),
                                     agent("missing-outcome", outcome: nil), agent("missing-unread", unread: nil), agent("unknown", "new-state")])),
                         ["Scout": items(item("1", chat: "item"))])
    let g = grouped(chats)
    #expect(Set(g.yourTurn.map(\.title)) == ["Chat question", "Chat failure", "Chat item"])
    #expect((g.lastCallCount, g.waitCount, g.unseenWaitCount) == (3, 3, 3))
    #expect(g.quiet.count == 5)
}

@Test func aResultReadInOrcaIsSeenButAWaitIsNot() throws {
    let g = try grouped(join(homes(home([agent("read", unread: false), agent("unread"), agent("wait", "waiting", unread: false), agent("failure", outcome: "failure", unread: false)]))))
    #expect(g.sessions.filter(\.isSeen).map(\.title) == ["Chat read"])
}

@Test func aSeenWaitStaysInLastCallAndRingsForANewQuestion() {
    func chat(_ since: Date) -> OrcaChat {
        OrcaChat(id: "a", title: "A", bot: "Scout", cwd: "Scout", signals: OrcaSignals(state: nil, items: 1, since: since), ask: "Which format?")
    }
    var marks = SessionMarks()
    marks.markSeen("orca:a", at: ago(20))
    let same = grouped([chat(ago(30))], marks: marks), new = grouped([chat(ago(10))], marks: marks)
    #expect((same.lastCallCount, same.unseenWaitCount) == (1, 0))
    #expect((new.lastCallCount, new.unseenWaitCount) == (1, 1))
}

@Test func aRowThatComesBackGivesNoSecondAlertAndAResultGivesNone() throws {
    let rows = try grouped(join(homes(home([agent("wait", "waiting"), agent("result")])))).sessions
    var sounds = PushQueue()
    func check(_ rows: [SessionRow]) -> [String] { sounds.check(rows, states: [.needsInput, .failed, .ready], idle: 0, awayMinutes: 0).map(\.title) }
    #expect(check([]).isEmpty)
    #expect(check(rows) == ["Chat wait"])
    #expect(check([]).isEmpty)
    #expect(check(rows).isEmpty)
}

/// The Items of a bot are dropped after a minute of failures: its failed turn shows again, which is no new alert.
@Test(arguments: [true, false])
func aRowThatFallsBackAfterAFailedCallGivesNoAlert(trackSeen: Bool) throws {
    let list = try homes(home([agent("a", outcome: "failure")])), items = try ["Scout": items(item("1", chat: "a"))]
    var mutes = OrcaMutes(), sounds = PushQueue()
    func alerts(_ chats: [OrcaChat]) -> [Int] {
        let g = grouped(chats, trackSeen: trackSeen)
        return [g.lastCallCount, g.unseenWaitCount, sounds.check(g.sessions, states: [.needsInput, .failed], idle: 0, awayMinutes: 0).count]
    }
    _ = alerts([])
    let before = join(list, items), after = join(list)
    #expect(alerts(mutes.apply(to: before, before: [])) == [1, 1, 1])
    #expect(alerts(mutes.apply(to: after, before: before, dropped: "items")) == [1, 0, 0])
    // It stays muted at the next polls, and the wait itself comes back as it was.
    #expect(alerts(mutes.apply(to: after, before: after)) == [1, 0, 0])
    #expect(alerts(mutes.apply(to: before, before: after)) == [1, 1, 0])
    // A real change is not muted.
    #expect(alerts(mutes.apply(to: after, before: before)) == [1, 1, 1])
}

@Test func aRowThatStillWaitsWhenTheCallRecoversAlerts() throws {
    let list = try ["Scout": items(item("1", chat: "a"))]
    let before = try join(homes(home([agent("a", "waiting")])), list), after = try join(homes(home([agent("a")])), list)
    var mutes = OrcaMutes(), sounds = PushQueue()
    func sound(_ chats: [OrcaChat]) -> Int { sounds.check(grouped(chats).sessions, states: [.needsInput], idle: 0, awayMinutes: 0).count }
    _ = sound([])
    #expect(sound(mutes.apply(to: before, before: [])) == 1)
    #expect(sound(mutes.apply(to: after, before: before, dropped: "chats")) == 0)
    // Another call says nothing about this one.
    mutes.recovered("items")
    #expect(sound(mutes.apply(to: after, before: after)) == 0)
    mutes.recovered("chats")
    let rows = mutes.apply(to: after, before: after)
    #expect(grouped(rows).unseenWaitCount == 1)
    #expect(sound(rows) == 1)
}

@Test func anOrcaChatGivesNoPushMessage() throws {
    #expect(try join(homes(home([agent("a", "waiting")]))).map(SessionRow.init(orca:)).map(PushMessage.init) == [nil])
}

@Test func theQuestionIsNeverInHistory() throws {
    let rows = try grouped(join(nil, ["Scout": items(item("1", chat: "a", question: "secret question"))])).sessions
    var tracker = WaitTracker()
    _ = tracker.check(rows, now: now) { _ in "Scout" }
    let line = try #require(tracker.check([], now: now) { _ in "Scout" }.first).line
    #expect(line.contains("Item chat"))
    #expect(!line.contains("secret"))
}

/// With no title from the user, Orca makes the task title from the first line of the task.
@Test func theTaskOfAWorkerIsNeverInHistory() throws {
    var rule = LastCallRule()
    rule.subAgents = true
    let chats = try join(homes(home([mainChat()]), workspace([worker("a", "waiting", with: ["taskTitle": "secret task"])])))
    let rows = group(chats.map(SessionRow.init(orca:)), query: "", rule: rule, now: now).sessions.flatMap(\.withChildren)
    var tracker = WaitTracker()
    _ = tracker.check(rows, now: now) { _ in "fern" }
    #expect(tracker.check([], now: now) { _ in "fern" }.map(\.title) == ["Scout"])
}
