import Foundation
import OSLog
import Synchronization
import Testing
@testable import AutoGitCore
@testable import Rounds
@testable import RoundsCore

private let chat = OrcaChat(id: "a", title: "Plan the photo import", bot: "Scout", cwd: "/Users/demo/Bots/Scout",
                            signals: OrcaSignals(state: "waiting", since: Date(timeIntervalSince1970: 100)))

@Test @MainActor func aChatThatDoesNotOpenStaysUnseen() async {
    let model = AppModel(banner: nil), row = SessionRow(orca: chat)
    model.openInOrca = { _ in false }
    #expect(await model.open(row) == false)
    #expect(model.marks.seen.isEmpty)
    #expect(model.openNotice == OpenNotice(text: "Orca could not open this chat. Open Orca and try again.", kind: .failed))
    model.openInOrca = { [unowned model] _ in
        // Not yet confirmed: the last notice is gone, and the row is not seen.
        #expect(model.openNotice == nil && model.marks.seen.isEmpty)
        return true
    }
    #expect(await model.open(row))
    #expect(model.marks.isSeen(row))
    #expect(model.openNotice == nil)
}

@Test @MainActor func aSecondOpenOfTheSameChatIsIgnoredWhileOneRuns() async {
    let model = AppModel(banner: nil), row = SessionRow(orca: chat)
    var calls = 0
    model.openInOrca = { [unowned model] _ in
        calls += 1
        if calls == 1 { #expect(await model.open(row) == false) }
        return true
    }
    #expect(await model.open(row))
    #expect(calls == 1)
    #expect(model.openNotice == nil)
}

/// The user closed the window or opened another row before Orca replied.
@Test @MainActor func aCanceledOpenDoesNothing() async {
    let model = AppModel(banner: nil), row = SessionRow(orca: chat)
    for opened in [true, false] {
        model.openInOrca = { [unowned model] _ in
            model.cancelOpen()
            return opened
        }
        #expect(await model.open(row) == false)
        #expect(model.marks.seen.isEmpty && model.openNotice == nil)
    }
}

@Test @MainActor func theNextOpenOfAnySourceClearsTheNotice() async {
    let model = AppModel(banner: nil)
    #expect(await model.open(SessionRow(orca: chat)) == false)
    #expect(model.openNotice != nil)
    // herdr has no monitor here, so nothing opens.
    #expect(await model.open(Demo.rows().herdr[0]))
    #expect(model.openNotice == nil)
}

@Test @MainActor func theWindowStaysOpenUntilOrcaConfirms() async {
    let model = AppModel(banner: nil), controller = PanelController(model: model), reports = Reports()
    controller.state.shown = true
    controller.open(SessionRow(orca: chat))
    #expect(await reports.reaches { model.openNotice != nil })
    try? await Task.sleep(for: .milliseconds(50))
    #expect(controller.state.shown && model.openNotice != nil)
    model.openInOrca = { _ in true }
    controller.open(SessionRow(orca: chat))
    #expect(await reports.reaches { !controller.state.shown })
}

/// Any close of the window cancels an open, but not the window that slides back by itself.
@Test(arguments: [false, true]) @MainActor func onlyAWindowThatSlidesBackKeepsTheOpen(pointerLeft: Bool) async {
    let model = AppModel(banner: nil), controller = PanelController(model: model), row = SessionRow(orca: chat)
    model.openInOrca = { _ in
        controller.close(pointerLeft: pointerLeft)
        return true
    }
    #expect(await model.open(row) == pointerLeft)
    #expect(model.marks.seen.isEmpty != pointerLeft)
}

@Test @MainActor func orcaIsOffUntilTheUserTurnsItOn() async {
    let model = AppModel(banner: nil), orca = FakeOrca(), monitor = Reports().monitor(orca)
    #expect(!model.orcaOn)
    model.connect(monitor)
    monitor.refresh()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(orca.calls.isEmpty)
    model.orcaOn = true
    #expect(await Reports().reaches { !orca.calls.isEmpty })
    model.orcaOn = false
}

/// Orca answers after the first check, and the Items of each bot after that.
@Test @MainActor func anOrcaWaitFromBeforeRoundsMakesNoSound() async {
    let model = AppModel(banner: nil), orca = FakeOrca(), reports = Reports()
    var queue = PushQueue(), sounds: [String] = [], waits: Set<String> = []
    model.learnRows = { queue.learn($0) }
    model.checkRows = { rows in
        waits.formUnion(rows.filter { $0.status.state == .needsInput }.map(\.id))
        sounds += queue.check(rows, states: [.needsInput], idle: 0, awayMinutes: 0).map(\.id)
    }
    model.checkRows([])
    model.connect(OrcaMonitor(run: orca.run, isInstalled: { true }, isRunning: { true }) { model.updateOrca($0) })
    model.orcaOn = true
    defer { model.orcaOn = false }
    #expect(await reports.reaches { waits == ["orca:a", "orca:b"] })
    #expect(sounds.isEmpty)
    orca.reply("bot item", FakeOrca.item(chat: "c", active: Int(Date().timeIntervalSince1970 * 1000)).replacing(#""uid":"1""#, with: #""uid":"2""#))
    model.refreshOrca()
    #expect(await reports.reaches { !sounds.isEmpty })
    #expect(sounds == ["orca:c"])
}

@Test func anOrcaRowNamesItsBot() {
    #expect(SessionRow(orca: chat).subtitle(folded: true, label: "Question") == "Question · Scout")
}

@Test func theDemoHasTheOrcaStates() {
    #expect(Demo.rows().orca.map(\.status.state) == [.needsInput, .needsInput, .needsInput, .ready, .ready, .background])
    #expect(!Demo.rows(quiet: true).orca.contains { $0.status.state.waits })
}

/// A made-up `orca` command: each call takes the reply of its first two words, with "on mini" after them for that server.
private final class FakeOrca: Sendable {
    private struct State { var replies: [String: String] = [:], calls: [[String]] = [], running = 0, most = 0, blocked: String? }
    private let state: Mutex<State>

    /// `blocked`: the calls with these two words wait until `release`.
    init(blocked: String? = nil, bots: [String] = ["Scout"]) {
        let names = bots.map { #"{"name":"\#($0)"}"# }.joined(separator: ",")
        state = Mutex(State(replies: [
            "worktree ps": Self.chat("waiting"),
            "bot list": #"{"ok":true,"result":{"bots":[\#(names)]}}"#,
            "bot item": Self.item(chat: "b"),
            "bot chats": #"{"ok":true,"result":{"chatId":"a","sessionId":"after-clear","focused":true}}"#,
        ], blocked: blocked))
    }

    static func chat(_ state: String) -> String {
        #"{"ok":true,"result":{"truncated":false,"worktrees":[{"hostId":"local","botHome":true,"bot":"Scout","path":"/Users/demo/Bots/Scout","agents":[{"orcaSessionId":"a","conversationName":"Scout","state":"\#(state)","stateStartedAt":100000,"activity":{"listed":true,"title":"A"}}]}]}}"#
    }
    static func item(chat: String, active: Int = 100_000) -> String {
        #"{"ok":true,"result":{"items":[{"uid":"1","title":"Pick","status":"needs_you","chat":{"id":"\#(chat)","title":"B"},"question":null,"snoozedUntil":null,"lastActivityAt":\#(active)}]}}"#
    }

    func reply(_ words: String, _ text: String?) { state.withLock { $0.replies[words] = text } }
    func release() { state.withLock { $0.blocked = nil } }
    func block(_ words: String) { state.withLock { $0.blocked = words } }
    func calls(_ words: String) -> Int { state.withLock { $0.calls.count { Self.words($0) == words } } }
    private static func words(_ arguments: [String]) -> String {
        (arguments.prefix(2) + arguments.filter { $0.hasPrefix("--environment=") }.map { "on " + $0.dropFirst("--environment=".count) }).joined(separator: " ")
    }
    var calls: [[String]] { state.withLock { $0.calls } }
    var mostItemsCalls: Int { state.withLock { $0.most } }

    func run(_ arguments: [String]) async -> CommandResult {
        let words = Self.words(arguments), isItems = words == "bot item"
        let text = state.withLock { s in
            s.calls.append(arguments)
            if isItems { s.running += 1; s.most = max(s.most, s.running) }
            return s.replies[words]
        }
        while state.withLock({ $0.blocked == words }) { try? await Task.sleep(for: .milliseconds(5)) }
        if isItems { state.withLock { $0.running -= 1 } }
        return CommandResult(status: text == nil ? 1 : 0, out: text ?? "", err: "")
    }
}

@MainActor private final class Reports {
    var isRunning = true, now = Date()
    var all: [OrcaMonitor.Report] = []
    var chats: [OrcaChat] { all.last?.chats ?? [] }
    var status: OrcaMonitor.Status { all.last?.status ?? .checking }
    var rows: [String] { chats.map(\.rowId) }
    func monitor(_ orca: FakeOrca) -> OrcaMonitor {
        OrcaMonitor(run: orca.run, isInstalled: { true }, isRunning: { self.isRunning }, now: { self.now }) { self.all.append($0) }
    }
    /// Waits at most 5 s.
    func reaches(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}

@Test @MainActor func aSlowItemsCallDoesNotDelayTheChatsAndAtMostThreeRun() async {
    let orca = FakeOrca(blocked: "bot item", bots: ["Scout", "Maple", "Birch", "Cedar"]), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { orca.mostItemsCalls == 3 })
    #expect(await reports.reaches { reports.chats.map(\.id) == ["a"] })
    // Another refresh overlaps no call.
    monitor.refresh()
    #expect(await reports.reaches { orca.calls.count { $0[0] == "worktree" } == 2 })
    #expect(orca.calls.count { $0[1] == "item" } == 3)
    orca.release()
    #expect(await reports.reaches { reports.status == .connected(2) && orca.calls.contains { $0.contains("--bot=Cedar") } })
    #expect(orca.mostItemsCalls == 3)
    monitor.stop()
}

@Test @MainActor func aFailedItemsCallKeepsTheChatRows() async {
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot item", #"{"ok":true,"result":{}}"#)
    monitor.start()
    #expect(await reports.reaches { reports.status == .noItems })
    #expect(reports.chats.map(\.id) == ["a"])
    orca.reply("worktree ps", nil)
    monitor.refresh()
    #expect(await reports.reaches { reports.status == .noAnswer })
    // The last rows stay until 60 s without a good reply.
    #expect(reports.chats.map(\.id) == ["a"])
    monitor.stop()
}

/// An agent started Rounds, and its Orca session is gone: `orca bot item` refuses a dead session ID.
@Test @MainActor func theItemsLoadWhenRoundsInheritedADeadSession() async throws {
    let program = FileManager.default.temporaryDirectory.appending(path: "orca-\(UUID().uuidString)").path, reports = Reports()
    let script = """
    #!/bin/sh
    case "$1 $2" in
    "worktree ps") echo '\(FakeOrca.chat("done"))' ;;
    "bot list") echo '{"ok":true,"result":{"bots":[{"name":"Scout"}]}}' ;;
    "bot item") test -z "$ORCA_AGENT_SESSION_ID" && echo '\(FakeOrca.item(chat: "b"))' ;;
    esac
    """
    #expect(FileManager.default.createFile(atPath: program, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]))
    let inherited = ProcessInfo.processInfo.environment["ORCA_AGENT_SESSION_ID"]
    setenv("ORCA_AGENT_SESSION_ID", "dead", 1)
    let monitor = OrcaMonitor(run: OrcaMonitor.command(program), isInstalled: { true }, isRunning: { true }) { reports.all.append($0) }
    defer {
        monitor.stop()
        if let inherited { setenv("ORCA_AGENT_SESSION_ID", inherited, 1) } else { unsetenv("ORCA_AGENT_SESSION_ID") }
        try? FileManager.default.removeItem(atPath: program)
    }
    monitor.start()
    #expect(await reports.reaches { [.noItems, .connected(2)].contains(reports.status) })
    #expect(reports.status == .connected(2) && reports.chats.contains { $0.id == "b" })
}

@Test @MainActor func anItemsReplyOfARemovedBotIsDropped() async {
    let orca = FakeOrca(blocked: "bot item"), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { orca.mostItemsCalls == 1 && !reports.chats.isEmpty })
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[]}}"#)
    monitor.refresh()
    #expect(await reports.reaches { orca.calls.count { $0[1] == "list" } == 2 })
    try? await Task.sleep(for: .milliseconds(200))
    orca.release()
    try? await Task.sleep(for: .milliseconds(200))
    #expect(reports.chats.map(\.id) == ["a"])
    monitor.stop()
}

@Test(arguments: [true, false]) @MainActor
func aReplyFromBeforeAQuitOrStopIsDropped(quit: Bool) async {
    let orca = FakeOrca(blocked: "worktree ps"), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot list", nil)
    monitor.start()
    #expect(await reports.reaches { orca.calls("worktree ps") == 1 && reports.status == .noItems })
    if quit { reports.isRunning = false; monitor.refresh(); reports.isRunning = true } else { monitor.stop(); monitor.start() }
    // Only the first reply has a chat.
    orca.reply("worktree ps", nil)
    var seen = false
    orca.release()
    #expect(await reports.reaches { seen = seen || !reports.chats.isEmpty; return reports.status == .noAnswer })
    #expect(!seen && reports.chats.isEmpty)
    monitor.stop()
}

/// The chat waits, and an Item of it too. After a minute without a chat reply only the Item is known, which is no alert;
/// when the chats load again and the Item still waits, it is one.
@Test @MainActor func oldRowsGoAfterAMinuteAndTheMuteEndsWithTheNextGoodReply() async {
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot item", FakeOrca.item(chat: "a"))
    monitor.start()
    #expect(await reports.reaches { reports.chats.map(\.signals.items) == [1] })
    orca.reply("worktree ps", nil)
    monitor.refresh()
    #expect(await reports.reaches { reports.status == .noAnswer })
    #expect(reports.chats.map(\.signals.state) == ["waiting"])
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("worktree ps") == 3 && reports.chats.map(\.signals.state) == [nil] })
    #expect(reports.chats.map(\.isMuted) == [true])
    orca.reply("worktree ps", FakeOrca.chat("done"))
    monitor.refresh()
    #expect(await reports.reaches { reports.chats.map(\.signals.state) == ["done"] })
    #expect(reports.chats.map(\.status.state) == [.needsInput] && reports.chats.map(\.isMuted) == [false])
    monitor.stop()
}

@Test @MainActor func aLaterCommentOnAQuestionIsNoNewWait() async {
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("worktree ps", FakeOrca.chat("done"))
    orca.reply("bot item", FakeOrca.item(chat: "a"))
    monitor.start()
    #expect(await reports.reaches { reports.chats.map(\.signals.items) == [1] })
    orca.reply("bot item", FakeOrca.item(chat: "a", active: 900_000))
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("bot item") == 2 })
    try? await Task.sleep(for: .milliseconds(100))
    #expect(reports.chats.map(\.signals.since) == [Date(timeIntervalSince1970: 100)])
    monitor.stop()
}

@Test @MainActor func openAsksForTheExactChatAndNeedsItsConfirmation() async {
    let orca = FakeOrca(), monitor = Reports().monitor(orca)
    // The session id is new after /clear; the chat id is the same.
    #expect(await monitor.open(chat))
    #expect(orca.calls == [["bot", "chats", "open", "a", "--bot=Scout", "--focus", "--json"]])
    orca.reply("bot chats", #"{"ok":true,"result":{"chatId":"other","focused":true}}"#)
    #expect(await monitor.open(chat) == false)
    orca.reply("bot chats", nil)
    #expect(await monitor.open(chat) == false)
}

/// `orca bot chats open` refuses a chat outside a bot home, so a worker there opens with its workspace.
@Test @MainActor func aWorkerOpensWithItsWorkspace() async {
    let orca = FakeOrca(), monitor = Reports().monitor(orca), id = "repo::/Users/demo/Work/fern"
    let worker = OrcaChat(id: "w", title: "Sort the photos", bot: "Scout", cwd: "/Users/demo/Work/fern", signals: chat.signals, parentId: "a", worktreeId: id)
    orca.reply("worktree activate", #"{"ok":true,"result":{"repoId":"repo","worktreeId":"\#(id)","activated":true,"hostWindow":"requested"}}"#)
    #expect(await monitor.open(worker))
    #expect(orca.calls == [["worktree", "activate", "--worktree", "id:" + id, "--json"]])
    orca.reply("worktree activate", #"{"ok":true,"result":{"repoId":"repo","worktreeId":"other","activated":true,"hostWindow":"requested"}}"#)
    #expect(await monitor.open(worker) == false)
}

@Test @MainActor func theConnectedCountLeavesOutTheWorkers() async {
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot item", #"{"ok":true,"result":{"items":[]}}"#)
    orca.reply("worktree ps", #"{"ok":true,"result":{"worktrees":[{"hostId":"local","botHome":true,"bot":"Scout","path":"/Users/demo/Bots/Scout","agents":[{"orcaSessionId":"a","paneKey":"p","state":"working","stateStartedAt":100000,"activity":{"listed":true,"title":"A"}},{"orcaSessionId":"w","parentPaneKey":"p","state":"working","stateStartedAt":100000}]}]}}"#)
    monitor.start()
    #expect(await reports.reaches { reports.status == .connected(1) })
    #expect(reports.chats.map(\.id) == ["a", "w"])
    monitor.stop()
}

// MARK: Bots on another Mac

private let mini = OrcaServer(name: "mini", on: "mini")

extension FakeOrca {
    private static let bots = #"{"ok":true,"result":{"bots":[{"name":"Scout"},{"name":"Scout","server":{"name":"mini","on":"mini"}}],"unreachable":[]}}"#

    /// The last turn of chat a failed.
    fileprivate static let failedChat = chat("done").replacing(#""state":"done""#, with: #""state":"done","mainAgent":{"outcome":"failure"}"#)

    /// A Scout on each Mac, with the same chat ids: chat a asks, and an Item of chat b.
    fileprivate static func twoMacs(blocked: String? = nil) -> FakeOrca {
        let orca = FakeOrca(blocked: blocked)
        orca.reply("bot list", bots)
        orca.reply("worktree ps on mini", chat("waiting"))
        orca.reply("bot item on mini", item(chat: "b"))
        return orca
    }
}

@Test @MainActor func theChatsAndItemsOfAnotherMacAreRowsOfTheirOwn() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { reports.status == .connected(4) })
    #expect(reports.rows == ["orca:a", "orca:b", "orca@mini:a", "orca@mini:b"])
    #expect(reports.chats.map { SessionRow(orca: $0).subtitle(folded: false, label: "Question") }
            == ["Question · Scout", "Question · Scout", "Question · Scout · mini", "Question · Scout · mini"])
    #expect(reports.all.last?.away == [])
    monitor.stop()
}

@Test @MainActor func aMacThatFailsLeavesTheRowsOfThisMac() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { reports.status == .connected(4) })
    orca.reply("worktree ps on mini", nil)
    orca.reply("bot item on mini", nil)
    // The bot list then leaves out its bots.
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[{"name":"Scout"}],"unreachable":[{"name":"mini"}]}}"#)
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("bot list") == 2 && orca.calls("bot item on mini") == 2 && reports.all.last?.away == ["mini cannot be reached."] })
    #expect(reports.rows.count == 4 && reports.status == .connected(4))
    let before = reports.all.count
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    // All at once: no report in between has a chat of that Mac with another state.
    let states = Set(reports.all[before...].flatMap(\.chats).filter { $0.server != nil }.map(\.status.state))
    #expect(states.isSubset(of: [.needsInput]))
    #expect(reports.status == .connected(2) && reports.all.last?.away == ["mini cannot be reached."])
    // Only one call asks whether it is back.
    let items = orca.calls("bot item on mini"), asks = orca.calls("worktree ps on mini")
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("worktree ps on mini") == asks + 1 })
    #expect(orca.calls("bot item on mini") == items)
    monitor.stop()
}

/// Its calls never end, one for each of its bots: this Mac goes on with all its calls.
@Test(arguments: ["worktree ps on mini", "bot item on mini", "bot list"]) @MainActor
func aCallThatHangsOnAnotherMacDelaysNothingHere(words: String) async {
    let orca = FakeOrca.twoMacs(blocked: words), reports = Reports(), monitor = reports.monitor(orca)
    let bots = ["Scout", "Maple", "Birch"].map { #"{"name":"\#($0)","server":{"name":"mini","on":"mini"}}"# }.joined(separator: ",")
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[{"name":"Scout"},\#(bots)]}}"#)
    // Its chat has no prompt, so it waits for the Items there.
    orca.reply("worktree ps on mini", FakeOrca.chat("done"))
    let hanging = words == "bot item on mini" ? 3 : 1
    monitor.start()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] && orca.calls(words) == hanging })
    orca.reply("bot item", FakeOrca.item(chat: "c").replacing(#""uid":"1""#, with: #""uid":"2""#))
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:c"] && reports.status == .connected(2) })
    #expect(orca.calls(words) == hanging)
    orca.release()
    monitor.stop()
}

/// The real time limit, with a program that sleeps for the other Mac.
@Test @MainActor func aMacThatDoesNotAnswerIsCalledAway() async {
    let program = FileManager.default.temporaryDirectory.appending(path: "orca-\(UUID().uuidString)").path, reports = Reports()
    let script = """
    #!/bin/sh
    case "$*" in
    *--environment=mini*) exec sleep 60 ;;
    "worktree ps"*) echo '\(FakeOrca.chat("done"))' ;;
    "bot list"*) echo '{"ok":true,"result":{"bots":[{"name":"Scout"},{"name":"Birch","server":{"name":"mini","on":"mini"}}]}}' ;;
    "bot item"*) echo '\(FakeOrca.item(chat: "b"))' ;;
    esac
    """
    #expect(FileManager.default.createFile(atPath: program, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]))
    let monitor = OrcaMonitor(run: OrcaMonitor.command(program), isInstalled: { true }, isRunning: { true }) { reports.all.append($0) }
    defer {
        monitor.stop()
        try? FileManager.default.removeItem(atPath: program)
    }
    monitor.start()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] && reports.status == .connected(2) })
    #expect(reports.all.last?.away == [])
    for _ in 0..<2 where reports.all.last?.away == [] { _ = await reports.reaches { reports.all.last?.away != [] } }
    #expect(reports.all.last?.away == ["mini cannot be reached."])
    #expect(reports.rows == ["orca:a", "orca:b"] && reports.status == .connected(2))
}

/// The turn of the chat failed, and its Item asks. The chats load before the Items: the row waits for both.
@Test @MainActor func aChatComesBackFromAnotherMacWithItsItem() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("worktree ps on mini", FakeOrca.failedChat)
    orca.reply("bot item on mini", FakeOrca.item(chat: "a"))
    monitor.start()
    #expect(await reports.reaches { reports.rows.contains("orca@mini:a") })
    let chats = orca.calls("worktree ps on mini")
    orca.reply("worktree ps on mini", nil)
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("worktree ps on mini") == chats + 1 && reports.all.last?.away != [] })
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    orca.reply("worktree ps on mini", FakeOrca.failedChat)
    orca.block("bot item on mini")
    monitor.refresh()
    #expect(await reports.reaches { reports.all.last?.away == [] })
    #expect(reports.rows == ["orca:a", "orca:b"])
    orca.release()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a"] })
    #expect(Set(reports.all.flatMap(\.chats).filter { $0.server != nil }.map(\.status.state)) == [.needsInput])
    monitor.stop()
}

/// The Items fail when the other Mac comes back, so its failed chat waits for them, with no row and no sound.
@Test @MainActor func aFailedItemsCallIsNoAnswerWhenAMacComesBack() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    var queue = PushQueue(), heard = 0
    func sounds() -> [String] {
        defer { heard = reports.all.count }
        return reports.all[heard...].flatMap { queue.check($0.chats.map(SessionRow.init(orca:)), states: [.needsInput, .failed], idle: 0, awayMinutes: 0) }.map(\.id)
    }
    orca.reply("worktree ps on mini", FakeOrca.failedChat)
    orca.reply("bot item on mini", FakeOrca.item(chat: "a"))
    monitor.start()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a"] })
    _ = sounds()
    orca.reply("worktree ps on mini", nil)
    monitor.refresh()
    #expect(await reports.reaches { reports.all.last?.away == ["mini cannot be reached."] })
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    orca.reply("bot item on mini", nil)
    orca.reply("worktree ps on mini", FakeOrca.failedChat)
    monitor.refresh()
    #expect(await reports.reaches { reports.all.last?.away == ["The Items on mini did not load."] })
    #expect(reports.rows == ["orca:a", "orca:b"])
    orca.reply("bot item on mini", FakeOrca.item(chat: "a"))
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a"] })
    #expect(Set(reports.all.flatMap(\.chats).filter { $0.server != nil }.map(\.status.state)) == [.needsInput])
    #expect(sounds() == [])
    monitor.stop()
}

/// The Items call that began before the other Mac went away answers after its rows are gone.
@Test @MainActor func aLateItemsReplyGivesNoRowOfAMacThatIsAway() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { reports.status == .connected(4) })
    orca.block("bot item on mini")
    orca.reply("worktree ps on mini", nil)
    monitor.refresh()
    #expect(await reports.reaches { orca.calls("bot item on mini") == 2 && reports.all.last?.away == ["mini cannot be reached."] })
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    orca.release()
    try? await Task.sleep(for: .milliseconds(300))
    #expect(reports.rows == ["orca:a", "orca:b"])
    // It answers again: its Item has a row, also with no chat in the list of chats.
    orca.reply("worktree ps on mini", FakeOrca.chat("waiting"))
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a", "orca@mini:b"] })
    monitor.stop()
}

/// The Items of the other Mac never load: a prompt there shows at once, and any other chat after a minute. A failed turn
/// makes no alert before the Items are known.
@Test @MainActor func aMacWithItemsThatDoNotLoadKeepsItsChats() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot item on mini", nil)
    monitor.start()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a"] && reports.all.last?.away == ["The Items on mini did not load."] })
    #expect(reports.status == .connected(3))
    orca.reply("worktree ps on mini", FakeOrca.failedChat)
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    reports.now += 61
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b", "orca@mini:a"] })
    #expect(reports.chats.last?.status.state == .failed && reports.chats.last?.isMuted == true)
    orca.reply("bot item on mini", #"{"ok":true,"result":{"items":[]}}"#)
    monitor.refresh()
    #expect(await reports.reaches { reports.chats.last?.status.state == .failed && reports.chats.last?.isMuted == false })
    monitor.stop()
}

/// The snooze of a question on this Mac ends in the same check that drops old values of the other Mac.
@Test(arguments: ["worktree ps on mini", "bot item on mini"]) @MainActor
func aMacThatFailsMutesNoQuestionOfThisMac(words: String) async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    let end = Int((reports.now.timeIntervalSince1970 + 60) * 1000)
    orca.reply("worktree ps", FakeOrca.chat("done"))
    orca.reply("bot item", FakeOrca.item(chat: "a").replacing(#""snoozedUntil":null"#, with: #""snoozedUntil":\#(end)"#))
    monitor.start()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca@mini:a", "orca@mini:b"] })
    #expect(reports.chats[0].status.state == .finished)
    orca.reply(words, nil)
    monitor.refresh()
    // A second call starts only after the reply of the first.
    #expect(await reports.reaches { reports.all.last?.away != [] && orca.calls("bot item") == 2 })
    let before = reports.all.count
    reports.now += 61
    // The question is due before any new reply comes in.
    orca.block("bot item")
    monitor.refresh()
    #expect(await reports.reaches { reports.chats.first?.status.state == .needsInput })
    #expect(!reports.all[before...].flatMap(\.chats).contains { $0.server == nil && $0.isMuted })
    orca.release()
    monitor.stop()
}

/// A Mac can stay away for days.
@Test @MainActor func aMacThatStaysAwayIsOneLineInTheLog() async throws {
    let name = "mini-" + UUID().uuidString, words = "worktree ps on " + name
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca), begin = Date()
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[{"name":"Scout"},{"name":"Scout","server":{"name":"\#(name)","on":"\#(name)"}}]}}"#)
    func lines() throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        return try store.getEntries(at: store.position(date: begin), matching: NSPredicate(format: "composedMessage CONTAINS %@", name)).map(\.composedMessage)
    }
    monitor.start()
    for count in 1...4 {
        #expect(await reports.reaches { orca.calls(words) == count })
        // Until the reply is in, a refresh overlaps no call.
        #expect(await reports.reaches { monitor.refresh(); return orca.calls(words) > count })
    }
    #expect(try lines().count == 1)
    monitor.stop()
}

/// Rounds started while the other Mac was away, so it knows only the name.
@Test @MainActor func aMacThatOrcaCannotReachIsNamed() async {
    let orca = FakeOrca(), reports = Reports(), monitor = reports.monitor(orca)
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[{"name":"Scout"}],"unreachable":[{"name":"mini"}]}}"#)
    monitor.start()
    #expect(await reports.reaches { reports.all.last?.away == ["mini cannot be reached."] && reports.status == .connected(2) })
    monitor.stop()
}

/// Orca on this Mac no longer has the server, or that Mac has no bots left.
@Test @MainActor func aMacThatLeftTheBotListHasNoRows() async {
    let orca = FakeOrca.twoMacs(), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { reports.status == .connected(4) })
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[{"name":"Scout"}],"unreachable":[]}}"#)
    monitor.refresh()
    #expect(await reports.reaches { reports.rows == ["orca:a", "orca:b"] })
    #expect(reports.all.last?.away == [])
    monitor.stop()
}

@Test @MainActor func aChatOpensOnItsOwnMac() async {
    let orca = FakeOrca(), monitor = Reports().monitor(orca)
    func remote(worktreeId: String? = nil) -> OrcaChat {
        OrcaChat(id: "a", title: "A", bot: "Scout", cwd: "mini:/Users/demo", signals: chat.signals, worktreeId: worktreeId, server: mini)
    }
    // Only that Mac confirms it: the reply of this Mac does not count.
    #expect(await monitor.open(remote()) == false)
    orca.reply("bot chats on mini", #"{"ok":true,"result":{"chatId":"a","focused":true}}"#)
    #expect(await monitor.open(remote()))
    orca.reply("worktree activate on mini", #"{"ok":true,"result":{"worktreeId":"w","activated":true,"hostWindow":"requested"}}"#)
    #expect(await monitor.open(remote(worktreeId: "w")))
    #expect(orca.calls.count == 3 && orca.calls.allSatisfy { $0.last == "--environment=mini" })
}

@Test @MainActor func anOpenOnAnotherMacMarksOnlyThatRowAndSaysWhere() async {
    let model = AppModel(banner: nil), local = SessionRow(orca: chat)
    let remote = SessionRow(orca: OrcaChat(id: chat.id, title: chat.title, bot: chat.bot, cwd: "mini:/Users/demo", signals: chat.signals, server: mini))
    model.openInOrca = { _ in false }
    #expect(await model.open(remote) == false)
    #expect(model.openNotice == OpenNotice(text: "Orca could not open this chat. Open Orca on mini and try again.", kind: .failed) && model.marks.seen.isEmpty)
    model.openInOrca = { $0.server == mini }
    // The window stays, as nothing opens on this Mac.
    #expect(await model.open(remote) == false)
    // The chat did open, so this is no failure.
    #expect(model.openNotice == OpenNotice(text: "Orca opened this chat on mini, not on this Mac.", kind: .info))
    #expect(model.marks.isSeen(remote) && !model.marks.isSeen(local))
    #expect(remote.openLabel == "Open in Orca on mini" && local.openLabel == "Open in Orca")
}

@Test @MainActor func anOpenOnAnotherMacLeavesOrcaOfThisMacBehind() async {
    let model = AppModel(banner: nil)
    var shown = 0
    (model.openInOrca, model.showOrca) = ({ _ in true }, { shown += 1 })
    _ = await model.open(SessionRow(orca: OrcaChat(id: "a", title: "A", bot: "Scout", cwd: "mini:/Users/demo", signals: chat.signals, server: mini)))
    #expect(shown == 0)
    #expect(await model.open(SessionRow(orca: chat)))
    #expect(shown == 1)
}

/// Two Macs can have the same chat id, so an open here does not stop an open there.
@Test @MainActor func theSameChatIdOnAnotherMacOpensWhileOneOpens() async {
    let model = AppModel(banner: nil), local = SessionRow(orca: chat)
    let remote = SessionRow(orca: OrcaChat(id: chat.id, title: "A", bot: "Scout", cwd: "mini:/Users/demo", signals: chat.signals, server: mini))
    var servers: [OrcaServer?] = []
    model.openInOrca = { [unowned model] in
        servers.append($0.server)
        if $0.server == nil { _ = await model.open(remote) }
        return true
    }
    // The last open wins.
    #expect(await model.open(local) == false)
    #expect(servers == [nil, mini])
    #expect(model.marks.isSeen(remote) && !model.marks.isSeen(local))
}
