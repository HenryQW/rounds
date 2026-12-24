import Darwin
import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

private func agents(_ status: String...) throws -> [HerdrAgent] {
    let list = status.enumerated().map { ["pane_id": "p\($0.offset)", "agent": "claude", "agent_status": $0.element, "cwd": "/project"] }
    return try parseHerdrAgents(JSONSerialization.data(withJSONObject: ["result": ["agents": list]]))
}

@Test @MainActor
func aFailedHerdrReadDoesNotStartAWaitAgain() throws {
    let model = AppModel(banner: nil)
    model.learnHerdrRows = { _ in }
    model.updateHerdr(try agents("blocked"), .connected(1))
    let since = try #require(model.herdrSnapshot.rows.first).status.since
    model.updateHerdr([], .notRunning)
    #expect(model.herdrSnapshot.rows.isEmpty)
    model.updateHerdr(try agents("blocked"), .connected(1))
    #expect(try #require(model.herdrSnapshot.rows.first).status.since == since)
}

@Test @MainActor
func onlyTheFirstHerdrAnswerIsLearned() throws {
    let model = AppModel(banner: nil)
    var learned: [[String]] = []
    model.learnHerdrRows = { learned.append($0.map(\.id)) }
    model.updateHerdr([], .notRunning)
    #expect(learned.isEmpty)
    let first = try agents("blocked")
    model.updateHerdr(first, .connected(1))
    model.updateHerdr(try agents("blocked", "blocked"), .connected(2))
    model.updateHerdr([], .notRunning)
    model.updateHerdr(first, .connected(1))
    #expect(learned == [model.herdrSnapshot.rows.map(\.id)])
}

@Test
func aWriteToAHerdrThatQuitIsAnError() throws {
    // Short, as a socket path has 103 bytes at most.
    let path = "/tmp/rounds-\(UUID().uuidString.prefix(8)).sock"
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    defer {
        close(listener)
        unlink(path)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    try #require(bound == 0 && listen(listener, 1) == 0)
    let client = try HerdrMonitor.connect(path: path)
    defer { close(client) }
    // The peer may still be open at the write, so the option is checked too.
    var noSignal: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
    #expect(getsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, &size) == 0 && noSignal != 0)
    close(accept(listener, nil, nil))
    #expect(throws: POSIXError.self) { try HerdrMonitor.send(client, "agent.list", [:]) }
}

@Test @MainActor
func aWaitFromBeforeRoundsSendsNoPushAndPlaysNoSound() throws {
    let store = PushStore(), model = AppModel(banner: nil)
    model.learnHerdrRows = { store.learn($0) }
    #expect(store.queue.check([], states: [.needsInput], idle: 0, awayMinutes: 0).isEmpty)
    #expect(store.soundQueue.check([], states: [.needsInput], idle: 0, awayMinutes: 0).isEmpty)
    model.updateHerdr(try agents("blocked"), .connected(1))
    let rows = model.herdrSnapshot.rows
    #expect(rows.map(\.status.state) == [.needsInput])
    #expect(store.queue.check(rows, states: [.needsInput], idle: 0, awayMinutes: 0).isEmpty)
    #expect(store.soundQueue.check(rows, states: [.needsInput], idle: 0, awayMinutes: 0).isEmpty)
}
