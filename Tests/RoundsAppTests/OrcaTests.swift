import Foundation
import Synchronization
import Testing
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

@Test func anOrcaRowNamesItsBot() {
    #expect(SessionRow(orca: chat).subtitle(folded: true, label: "Question") == "Question · Scout")
}

@Test func theDemoHasTheOrcaStates() {
    #expect(Demo.rows().orca.map(\.status.state) == [.needsInput, .needsInput, .needsInput, .ready, .ready, .background])
    #expect(!Demo.rows(quiet: true).orca.contains { $0.status.state.waits })
}

/// A made-up `orca` command: each call takes the reply of its first two words.
private final class FakeOrca: Sendable {
    private struct State { var replies: [String: String] = [:], calls: [[String]] = [], running = 0, most = 0 }
    private let state = Mutex(State())
    /// Items calls wait here while it is closed.
    let gate = DispatchSemaphore(value: 0)
    let blocksItems: Bool

    init(blocksItems: Bool = false, bots: [String] = ["Scout"]) {
        self.blocksItems = blocksItems
        let names = bots.map { #"{"name":"\#($0)"}"# }.joined(separator: ",")
        state.withLock {
            $0.replies = [
                "worktree ps": #"{"ok":true,"result":{"truncated":false,"worktrees":[{"hostId":"local","botHome":true,"bot":"Scout","path":"/Users/demo/Bots/Scout","agents":[{"orcaSessionId":"a","conversationName":"A","state":"waiting","stateStartedAt":100000,"activity":{"listed":true}}]}]}}"#,
                "bot list": #"{"ok":true,"result":{"bots":[\#(names)]}}"#,
                "bot item": #"{"ok":true,"result":{"items":[{"uid":"1","title":"Pick","status":"needs_you","chat":{"id":"b","title":"B"},"question":null,"snoozedUntil":null,"lastActivityAt":100000}]}}"#,
                "bot chats": #"{"ok":true,"result":{"chatId":"a","sessionId":"after-clear","focused":true}}"#,
            ]
        }
    }

    func reply(_ words: String, _ text: String?) { state.withLock { $0.replies[words] = text } }
    var calls: [[String]] { state.withLock { $0.calls } }
    var mostItemsCalls: Int { state.withLock { $0.most } }

    func run(_ arguments: [String]) -> CommandOutput? {
        let isItems = arguments[1] == "item"
        let text = state.withLock { s in
            s.calls.append(arguments)
            if isItems { s.running += 1; s.most = max(s.most, s.running) }
            return s.replies[arguments.prefix(2).joined(separator: " ")]
        }
        if isItems {
            if blocksItems { gate.wait() }
            state.withLock { $0.running -= 1 }
        }
        return CommandOutput(status: text == nil ? 1 : 0, stdout: Data((text ?? "").utf8), stderr: Data(), timedOut: false)
    }
}

@MainActor private final class Reports {
    var isRunning = true
    var chats: [OrcaChat] = [], status = OrcaMonitor.Status.checking
    func monitor(_ orca: FakeOrca) -> OrcaMonitor {
        OrcaMonitor(run: orca.run, isInstalled: { true }, isRunning: { self.isRunning }) { (self.chats, self.status) = ($0, $1) }
    }
    /// Waits at most 5 s.
    func reaches(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}

@Test @MainActor func aSlowItemsCallDoesNotDelayTheChatsAndAtMostThreeRun() async {
    let orca = FakeOrca(blocksItems: true, bots: ["Scout", "Maple", "Birch", "Cedar"]), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { orca.mostItemsCalls == 3 })
    #expect(await reports.reaches { reports.chats.map(\.id) == ["a"] })
    // Another refresh overlaps no call.
    monitor.refresh()
    #expect(await reports.reaches { orca.calls.count { $0[0] == "worktree" } == 2 })
    #expect(orca.calls.count { $0[1] == "item" } == 3)
    for _ in 0..<20 { orca.gate.signal() }
    #expect(await reports.reaches { reports.status == .connected(2) && orca.calls.contains { $0.contains("Cedar") } })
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

@Test @MainActor func anItemsReplyOfARemovedBotIsDropped() async {
    let orca = FakeOrca(blocksItems: true, bots: ["Maple"]), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { orca.mostItemsCalls == 1 && !reports.chats.isEmpty })
    orca.reply("bot list", #"{"ok":true,"result":{"bots":[]}}"#)
    monitor.refresh()
    #expect(await reports.reaches { orca.calls.count { $0[1] == "list" } == 2 })
    try? await Task.sleep(for: .milliseconds(200))
    orca.gate.signal()
    try? await Task.sleep(for: .milliseconds(200))
    #expect(reports.chats.map(\.id) == ["a"])
    monitor.stop()
}

@Test @MainActor func aReplyFromBeforeOrcaQuitIsDropped() async {
    let orca = FakeOrca(blocksItems: true), reports = Reports(), monitor = reports.monitor(orca)
    monitor.start()
    #expect(await reports.reaches { orca.mostItemsCalls == 1 && !reports.chats.isEmpty })
    reports.isRunning = false
    monitor.refresh()
    #expect(reports.chats.isEmpty && reports.status == .notRunning)
    orca.gate.signal()
    try? await Task.sleep(for: .milliseconds(200))
    #expect(reports.chats.isEmpty && reports.status == .notRunning)
    monitor.stop()
}

@Test @MainActor func openAsksForTheExactChatAndNeedsItsConfirmation() async {
    let orca = FakeOrca(), monitor = Reports().monitor(orca)
    // The session id is new after /clear; the chat id is the same.
    #expect(await monitor.open(chat))
    #expect(orca.calls == [["bot", "chats", "open", "a", "--bot", "Scout", "--focus", "--json"]])
    orca.reply("bot chats", #"{"ok":true,"result":{"chatId":"other","focused":true}}"#)
    #expect(await monitor.open(chat) == false)
    orca.reply("bot chats", nil)
    #expect(await monitor.open(chat) == false)
}
