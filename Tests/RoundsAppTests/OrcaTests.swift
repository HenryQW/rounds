import Foundation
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
    #expect(model.openNotice == "Orca could not open this chat. Open Orca and try again.")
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
    model.connect(OrcaMonitor(run: orca.run, isInstalled: { true }, isRunning: { true }) { model.updateOrca($0, $1) })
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

/// A made-up `orca` command: each call takes the reply of its first two words.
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
    func calls(_ words: String) -> Int { state.withLock { $0.calls.count { $0.prefix(2).joined(separator: " ") == words } } }
    var calls: [[String]] { state.withLock { $0.calls } }
    var mostItemsCalls: Int { state.withLock { $0.most } }

    func run(_ arguments: [String]) async -> CommandResult {
        let words = arguments.prefix(2).joined(separator: " "), isItems = words == "bot item"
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
    var chats: [OrcaChat] = [], status = OrcaMonitor.Status.checking
    func monitor(_ orca: FakeOrca) -> OrcaMonitor {
        OrcaMonitor(run: orca.run, isInstalled: { true }, isRunning: { self.isRunning }, now: { self.now }) { (self.chats, self.status) = ($0, $1) }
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
    let monitor = OrcaMonitor(run: OrcaMonitor.command(program), isInstalled: { true }, isRunning: { true }) { (reports.chats, reports.status) = ($0, $1) }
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
    let orca = FakeOrca(blocked: "bot item", bots: ["Maple"]), reports = Reports(), monitor = reports.monitor(orca)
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
