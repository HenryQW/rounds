import Foundation
import Testing
@testable import AutoGitCore

private let t0 = Date(timeIntervalSince1970: 1_796_637_600)

/// The app around the core: a real record, and fakes for the settings, Orca, `gh` and the event command.
@MainActor private final class App: RecordStore {
    let dir = FileManager.default.temporaryDirectory.appending(path: "sweep-\(UUID().uuidString)")
    let store: ActionStore
    var config = ConfigFields()
    var isOn = true
    var orca = Orca.State.running
    var sendError: String?
    var duringSend: () async -> Void = {}
    var sent: [EventPayload] = []
    var log: [String] = []
    var approvals = 0
    private(set) var sweep: EventSweep!

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = try ActionStore(path: dir.appending(path: "auto-git.sqlite"))
        config.approve.enabled = true
        config.approve.authors = ["alice"]
        config.approve.reviewer = "bot:Checker"
        config.events.command = Orca.command
        sweep = EventSweep(store: self, calls: .init(
            isOn: { [unowned self] in isOn }, settings: { [unowned self] in config }, orca: { [unowned self] _ in orca },
            mergeCommit: { _ in nil },
            send: { [unowned self] p, _ in
                sent.append(p)
                await duringSend()
                return sendError
            },
            log: { [unowned self] in log.append($1) }))
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func write<T>(_ body: (ActionStore) throws -> T) -> T? {
        do { return try body(store) } catch { Issue.record(error); return nil }
    }

    /// One live pass. `duringApproval` runs in each approval. Returns the log lines of its actions.
    @discardableResult
    func pass(_ prs: [ApproveCandidate], duringApproval: () -> Void = {}) async throws -> [String] {
        let id = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
        var lines: [String] = []
        let stopped = await Pass.run(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: prs), config: config,
                                     store: self, settings: { (config, nil) }, off: { isOn ? nil : "off" },
                                     sending: { sweep.sending },
                                     write: { _ in approvals += 1; duringApproval(); return nil }) { action, error in
            lines.append(error ?? action.line(done: true))
            return write { try $0.insert(action.record(passID: id, error: error, at: t0, dryRun: false)) } != nil
        }
        #expect(stopped == nil)
        return lines
    }
}

private func pr(_ n: Int, head: String = "a1", rollup: String = "SUCCESS") -> ApproveCandidate {
    ApproveCandidate(number: n, url: URL(string: "https://github.com/acme/api/pull/\(n)")!, repo: "acme/api", author: "alice",
                     isDraft: false, base: "dev", headOid: head, rollupState: rollup, title: "Add an export")
}

@MainActor @Test func aPassQueuesAReviewAndTheSweepSendsItOnce() async throws {
    let app = try App()
    #expect(try await app.pass([pr(1)]) == ["queued a review by bot:Checker of https://github.com/acme/api/pull/1 (alice)"])
    #expect(try app.store.pendingEvents().map(\.number) == [1] && app.sent.isEmpty)
    // The next pass reads the record, before and after the send.
    #expect(try await app.pass([pr(1)]) == ["skip https://github.com/acme/api/pull/1 (alice): review queued, not sent yet"])
    await app.sweep.run()
    #expect(app.sent.map(\.kind) == [.review] && app.sent[0].recipient == "bot:Checker" && app.sent[0].mergeMethod == nil)
    #expect(app.log == ["event review https://github.com/acme/api/pull/1 to bot:Checker"])
    #expect(try await app.pass([pr(1)]) == ["skip https://github.com/acme/api/pull/1 (alice): review sent for this commit and base"])
    await app.sweep.run()
    #expect(app.sent.count == 1 && app.approvals == 0)
    // The send stored its payload: a review again, also after a reopen.
    #expect(try ActionStore(path: app.dir.appending(path: "auto-git.sqlite")).eventNotices().map(\.payload.kind) == [.review])
}

@MainActor @Test func anApprovalRefusedDuringAPassGoesToTheReviewerInTheNext() async throws {
    let app = try App()
    app.config.approve.reviewer = ""
    let lines = try await app.pass([pr(1), pr(2)]) { app.config.approve.reviewer = "bot:Checker" }
    #expect(app.approvals == 1)
    #expect(lines.last == "not approved: Auto Review now asks a bot")
    #expect(try app.store.pendingEvents().isEmpty)
    // GitHub's search leaves out PR 1, which got the approval.
    try await app.pass([pr(2)])
    #expect(app.approvals == 1)
    #expect(try app.store.pendingEvents().map(\.number) == [2])
}

@MainActor @Test func withNoBotPickedAPassNeitherApprovesNorAsks() async throws {
    let app = try App()
    app.config.approve.reviewer = ApproveSettings.noBot
    #expect(try await app.pass([pr(1)]).isEmpty)
    await app.sweep.run()
    #expect(try app.store.eventNotices().isEmpty)
    #expect(app.approvals == 0 && app.sent.isEmpty)
}

@MainActor @Test func withNoBotPickedDuringAPassTheApprovalsLeftStop() async throws {
    let app = try App()
    app.config.approve.reviewer = ""
    try await app.pass([pr(1), pr(2), pr(3)]) { app.config.approve.reviewer = ApproveSettings.noBot }
    await app.sweep.run()
    #expect(app.approvals == 1 && app.sent.isEmpty)
}

@MainActor @Test func aWaitingReviewHasNoRecipientWithNoBotPicked() async throws {
    let app = try App()
    // PR 1 has a try at an earlier bot, PR 2 has none.
    try await app.pass([pr(1)])
    app.sendError = "status 1: x"
    await app.sweep.run()
    try await app.pass([pr(1), pr(2)])
    app.config.approve.reviewer = ApproveSettings.noBot
    app.sendError = nil
    await app.sweep.run()
    #expect(app.sent.map(\.number) == [1])
    try await app.pass([pr(1), pr(2)])
    await app.sweep.run()
    #expect(try app.store.eventNotices().map(\.number) == [1] && app.sent.count == 1)
    app.config.approve.reviewer = "bot:Other"
    try await app.pass([pr(1), pr(2)])
    await app.sweep.run()
    #expect(app.sent.dropFirst().map(\.recipient) == ["bot:Other", "bot:Other"])
    #expect(Set(app.sent.dropFirst().map(\.number)) == [1, 2] && app.approvals == 0)
}

@MainActor @Test func aPassDeletesOnlyTheUnsentReviewsThatItDoesNotWant() async throws {
    let app = try App()
    try await app.pass([pr(1)])
    await app.sweep.run()
    try await app.pass([pr(1), pr(2), pr(3)])
    try await app.pass([pr(1, rollup: "PENDING"), pr(2), pr(3, rollup: "FAILURE")])
    #expect(try app.store.eventNotices().map(\.number) == [1, 2])
}

@MainActor @Test func aPassWithHouseRulesOffQueuesNothing() async throws {
    let app = try App()
    app.isOn = false
    #expect(try await app.pass([pr(1)]) == ["off"])
    #expect(try app.store.pendingEvents().isEmpty)
}

@MainActor @Test func theSweepSendsOldestFirstAndAFailureMovesBack() async throws {
    let app = try App()
    for (n, seconds) in [(1, 20), (2, 0), (3, 10)] {
        try app.store.apply(Events.review(pr(n), reviewer: "bot:Checker", reasons: [], config: app.config, at: t0), at: t0.addingTimeInterval(Double(seconds)))
    }
    app.sendError = "status 1: x"
    await app.sweep.run()
    #expect(app.sent.map(\.number) == [2, 3, 1])
    #expect(try app.store.eventNotices().map(\.tries) == [1, 1, 1])
    for _ in 0..<5 { await app.sweep.run() }
    #expect(app.sent.count == 15)
    #expect(app.log.filter { $0.hasSuffix("status 1: x; no more tries after 5") }.count == 3)
}

@MainActor @Test func aQueuedReviewOfARepositoryOutsideTheListIsNotSentOrTriedAgain() async throws {
    let app = try App()
    try await app.pass([pr(1)])
    app.config.approve.repos = ["acme/web"]
    await app.sweep.run()
    #expect(app.sent.isEmpty)
    app.config.approve.repos = ["acme/*"]
    app.sendError = "timed out"
    await app.sweep.run()
    #expect(app.sent.count == 1)
    app.config.approve.repos = ["acme/web"]
    await app.sweep.run()
    #expect(app.sent.count == 1 && app.approvals == 0)
}

@MainActor @Test func reviewsWaitForOrcaAndTheLogSaysSoOnce() async throws {
    let app = try App()
    try await app.pass([pr(1)])
    app.orca = .notRunning
    app.isOn = false
    await app.sweep.run()
    #expect(app.log.isEmpty)
    app.isOn = true
    await app.sweep.run()
    await app.sweep.run()
    #expect(app.sent.isEmpty && app.log == ["1 review notice waits: Orca is not running"])
    #expect(try app.store.pendingEvents().map(\.tries) == [0])
    app.config.events.command = []
    await app.sweep.run()
    #expect(app.log.last == "1 review notice waits: the event command is empty")
    app.config.events.command = Orca.command
    app.orca = .running
    app.isOn = false
    await app.sweep.run()
    #expect(app.sent.isEmpty)
    app.isOn = true
    await app.sweep.run()
    #expect(app.sent.map(\.number) == [1])
}

@MainActor @Test func aSendThatFailsForAPRNoLongerWantedIsNotSentAgain() async throws {
    let app = try App()
    try await app.pass([pr(1)])
    app.sendError = "timed out"
    // The PR goes red during the send, and that pass asks for one more sweep.
    app.duringSend = {
        _ = try? await app.pass([pr(1, rollup: "FAILURE")])
        await app.sweep.run()
    }
    await app.sweep.run()
    #expect(app.sent.count == 1)
    app.duringSend = {}
    app.sendError = nil
    await app.sweep.run()
    #expect(app.sent.count == 1)
    // Green again: it goes on with its tries.
    try await app.pass([pr(1)])
    #expect(try app.store.pendingEvents().map(\.tries) == [1])
    await app.sweep.run()
    #expect(app.sent.count == 2)
}

@MainActor @Test func aSendThatWorksForAPRNoLongerWantedCounts() async throws {
    let app = try App()
    try await app.pass([pr(1)])
    app.duringSend = { _ = try? await app.pass([pr(1, rollup: "PENDING")]) }
    await app.sweep.run()
    app.duringSend = {}
    try await app.pass([pr(1)])
    await app.sweep.run()
    #expect(app.sent.count == 1)
}
