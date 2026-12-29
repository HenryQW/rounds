import Foundation
import Testing
@testable import AutoGitCore

private let t0 = Date(timeIntervalSince1970: 1_796_637_600)

/// The app around the core: a real record, and fakes for the settings, Orca, `gh` and the event command.
@MainActor private final class App: RecordStore {
    let dir = FileManager.default.temporaryDirectory.appending(path: "sweep-\(UUID().uuidString)")
    private(set) var store: ActionStore!
    var config = ConfigFields()
    var isOn = true
    var isStarted = true
    var orca = Orca.State.running
    var sendError: String?
    var duringSend: () async -> Void = {}
    var sent: [EventPayload] = []
    var log: [String] = []
    var approvals = 0
    var merges: [[String]] = []
    var done = Notice.Done()
    private(set) var sweep: EventSweep!

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = try ActionStore(path: dir.appending(path: "auto-git.sqlite"))
        config.approve.enabled = true
        config.approve.authors = ["alice"]
        config.approve.reviewer = "bot:Checker"
        config.events.command = Orca.command
        sweep = EventSweep(store: self, calls: .init(
            isOn: { [unowned self] in isOn }, isStarted: { [unowned self] in isStarted }, settings: { [unowned self] in config }, orca: { [unowned self] _ in orca },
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

    /// The app quits and starts again: the record closes and opens.
    func restart() throws {
        store = nil
        store = try ActionStore(path: dir.appending(path: "auto-git.sqlite"))
    }

    /// One live pass. `duringWrite` runs in each approval and merge. Returns the log lines of its actions.
    @discardableResult
    func pass(_ prs: [ApproveCandidate], merging: [PullRequest] = [], duringWrite: () -> Void = {}) async throws -> [String] {
        let id = try store.beginPass(source: .app, trigger: .schedule, dryRun: false, at: t0)
        var lines: [String] = []
        let stopped = await Pass.run(.init(user: GitHubUser(login: "me", avatarURL: nil), prs: merging, approveCandidates: prs), config: config,
                                     store: self, settings: { (config, nil) }, off: { !isOn ? "off" : isStarted ? nil : "stopped" },
                                     sending: { sweep.sending },
                                     write: { args in
                                         if args.first == "pr" { merges.append(args) } else { approvals += 1 }
                                         duringWrite()
                                         return nil
                                     }) { action, error in
            done.add(action, error: error)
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
    #expect(lines.last == "skip https://github.com/acme/api/pull/2 (alice): Auto Review settings changed during the pass")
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
    #expect(try await app.pass([pr(1)]) == ["skip https://github.com/acme/api/pull/1 (alice): off"])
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

// MARK: Stop and a changed rule during a pass

private func mine(_ n: Int, base: String = "dev") -> PullRequest {
    var pr = mergeablePR()
    pr.number = n
    pr.url = URL(string: "https://github.com/\(pr.repo)/pull/\(n)")!
    pr.base = base
    return pr
}

/// Approves, merges and asks nobody.
@MainActor private func directApp() throws -> App {
    let app = try App()
    app.config.approve.reviewer = ""
    app.config.merge.enabled = true
    return app
}

@MainActor @Test(arguments: [true, false]) func stopEndsTheWritesLeftWithNoError(duringTheFetch: Bool) async throws {
    let app = try directApp()
    if duringTheFetch { app.isStarted = false }
    let lines = try await app.pass([pr(1), pr(2)], merging: [mine(7), mine(8)]) { app.isStarted = false }
    #expect(app.approvals == (duringTheFetch ? 0 : 1) && app.merges.isEmpty)
    #expect(lines.suffix(3) == ["skip https://github.com/acme/api/pull/2 (alice): stopped",
                                "skip \(mine(7).url) (merge): stopped", "skip \(mine(8).url) (merge): stopped"])
    #expect(app.done.errors == 0)
}

@MainActor @Test func stopQueuesNoReview() async throws {
    let app = try App()
    app.isStarted = false
    #expect(try await app.pass([pr(1)]) == ["skip https://github.com/acme/api/pull/1 (alice): stopped"])
    #expect(try app.store.pendingEvents().isEmpty && app.done.errors == 0)
}

@MainActor @Test func aMergeUsesTheRulesOfItsStart() async throws {
    let changes: [(String, (inout ConfigFields) -> Void)] = [
        ("Auto Merge is off", { $0.merge.enabled = false }),
        ("no Auto Merge into dev", { $0.merge.bases = ["develop"] }),
        ("label ship missing", { $0.merge.requireLabel = "ship" }),
    ]
    for (why, change) in changes {
        let app = try directApp()
        let lines = try await app.pass([], merging: [mine(7), mine(8), mine(9)]) { change(&app.config) }
        #expect(app.merges.count == 1)
        #expect(lines.dropFirst() == ["skip \(mine(8).url) (merge): \(why)", "skip \(mine(9).url) (merge): \(why)"])
    }
    let app = try directApp()
    app.config.merge.deleteBranch = true
    try await app.pass([], merging: [mine(7), mine(8)]) {
        app.config.merge.deleteBranch = false
        app.config.merge.method = [mine(8).repo: "rebase"]
    }
    #expect(app.merges.last == MergeRules.ghArguments(mine(8), settings: app.config.merge))
    #expect(app.merges.count == 2 && app.merges[0].contains("--delete-branch") && !app.merges[1].contains("--delete-branch"))
}

@MainActor @Test func anApprovalNeedsTheRulesOfItsPlan() async throws {
    let changes: [(inout ApproveSettings) -> Void] = [
        { $0.authors = ["bob"] }, { $0.owners = ["other"] }, { $0.excludeBases = ["dev"] }, { $0.skipKeywords = ["hold"] },
    ]
    for change in changes {
        let app = try directApp()
        let lines = try await app.pass([pr(1), pr(2)]) { change(&app.config.approve) }
        #expect(app.approvals == 1)
        #expect(lines.last == "skip https://github.com/acme/api/pull/2 (alice): Auto Review settings changed during the pass")
        #expect(app.done.errors == 0)
    }
}

@MainActor @Test func aReviewWaitsWhileStoppedAndAMergeNoticeGoes() async throws {
    let app = try App()
    app.config.events.routes = [EventRoute(repo: "o/*", recipient: "bot:Mine")]
    try await app.pass([pr(1)])
    for e in Events.changes(prs: [], merges: [(mine(7), nil)], config: app.config, at: t0) { try app.store.apply(e, at: t0) }
    app.isStarted = false
    await app.sweep.run()
    #expect(app.sent.map(\.kind) == [.merged])
    app.isStarted = true
    await app.sweep.run()
    #expect(app.sent.map(\.kind) == [.merged, .review])
}

@MainActor @Test func aReviewIsNotSentAfterItsRuleIsTakenAway() async throws {
    let changes: [(inout ApproveSettings) -> Void] = [
        { $0.authors = ["bob"] }, { $0.owners = ["other"] }, { $0.excludeBases = ["dev"] },
    ]
    for change in changes {
        let app = try App()
        try await app.pass([pr(1)])
        change(&app.config.approve)
        await app.sweep.run()
        #expect(app.sent.isEmpty)
    }
}

@MainActor @Test func aRuleThatChangesDuringAPassTakesBackItsReviews() async throws {
    let app = try App()
    app.config.merge.enabled = true
    try await app.pass([pr(1)], merging: [mine(7)]) { app.config.approve.skipKeywords = ["export"] }
    #expect(app.merges.count == 1)
    #expect(try app.store.pendingEvents().isEmpty)
}

@MainActor @Test func stopDuringAnEarlierSendHoldsTheReview() async throws {
    let app = try App()
    app.config.events.routes = [EventRoute(repo: "o/*", recipient: "bot:Mine")]
    for e in Events.changes(prs: [], merges: [(mine(7), nil)], config: app.config, at: t0) { try app.store.apply(e, at: t0) }
    try await app.pass([pr(1)])
    app.duringSend = { app.isStarted = false }
    await app.sweep.run()
    #expect(app.sent.map(\.kind) == [.merged])
    app.isStarted = true
    app.duringSend = {}
    await app.sweep.run()
    #expect(app.sent.map(\.kind) == [.merged, .review])
}

/// The thread pool is full, so a send that leaves the main actor starts its program late. The job below stands for a
/// Stop: when it runs, the program must be started.
@MainActor @Test func aSendStartsItsProgramBeforeAStopCanRun() async throws {
    let app = try App()
    let mark = app.dir.appending(path: "ran").path
    guard case .queue(let review, _) = Events.review(pr(1), reviewer: "bot:Checker", reasons: [], config: app.config, at: t0) else { return }
    for _ in 0..<ProcessInfo.processInfo.activeProcessorCount * 2 { Task.detached { usleep(1_500_000) } }
    usleep(50_000)
    let stop = Task { @MainActor in
        // The main actor is held here: only a program that is started already can make the file.
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: mark) { usleep(20_000) }
        return FileManager.default.fileExists(atPath: mark)
    }
    _ = await Events.send(review, command: ["/usr/bin/touch", mark], env: nil, isolation: MainActor.shared)
    #expect(await stop.value)
}

// MARK: Review requests

private let r1 = Date(timeIntervalSince1970: 1_798_622_142), r2 = r1.addingTimeInterval(3600)
private let stamp1 = "2026-12-30T09:15:42Z", stamp2 = "2026-12-30T10:15:42Z"

private func requested(_ at: Date = r1, head: String = "a1", rollup: String = "SUCCESS", reviewedBefore: Bool = false, byAuthors: Bool = false) -> ApproveCandidate {
    ApproveCandidate(number: 1, url: URL(string: "https://github.com/acme/api/pull/1")!, repo: "acme/api", author: "carol", isDraft: false, base: "dev",
                     headOid: head, rollupState: rollup, title: "Add an export", byAuthors: byAuthors,
                     request: ReviewRequest(at: at, reviewedBefore: reviewedBefore))
}

/// The same PR when its author is on both lists and no request is open.
private func unasked(head: String) -> ApproveCandidate {
    var pr = requested(head: head, byAuthors: true)
    pr.request = nil
    return pr
}

@MainActor private func requestApp(authors: [String] = []) throws -> App {
    let app = try App()
    app.config.approve.authors = authors
    app.config.approve.requestAuthors = ["Carol"]
    return app
}

@MainActor private extension App {
    /// One pass and one sweep, as each interval runs them. Returns the reason of the skip, or nil when it queued a review.
    func round(_ prs: [ApproveCandidate]) async throws -> String? {
        let line = try await pass(prs).first
        await sweep.run()
        return line.flatMap { $0.hasPrefix("skip") ? String($0.split(separator: ": ", maxSplits: 1).last!) : nil }
    }

    var requests: [String?] { sent.map(\.requestedAt) }
}

@MainActor @Test(arguments: [false, true]) func eachRequestSendsOneReviewOverManyPasses(restarts: Bool) async throws {
    let app = try requestApp()
    func round(_ prs: [ApproveCandidate]) async throws -> String? {
        if restarts { try app.restart() }
        return try await app.round(prs)
    }
    #expect(try await round([requested(rollup: "PENDING")]) == "review requested; CI running")
    #expect(app.sent.isEmpty)
    #expect(try await round([requested()]) == nil)
    #expect(app.requests == [stamp1])
    #expect(try await round([requested()]) == "review sent for this request")
    #expect(try await round([requested(head: "b2")]) == "review sent for this request")
    // The change request of the bot answers it, so the PR is no candidate. Then carol asks again at the same commit.
    _ = try await round([])
    #expect(try await round([requested(r2, reviewedBefore: true)]) == nil)
    #expect(app.requests == [stamp1, stamp2])
    #expect(try await round([requested(r2, reviewedBefore: true)]) == "review sent for this request")
    #expect(app.sent.count == 2 && app.approvals == 0)
    #expect(app.sent.allSatisfy { $0.recipient == "bot:Checker" && $0.author == "carol" })
}

@MainActor @Test func aPRInBothListsGetsEachCommitAndEachLaterRequestOnce() async throws {
    let app = try requestApp(authors: ["carol"])
    // Asked when the PR opened: one review, for the commit.
    #expect(try await app.round([requested(byAuthors: true)]) == nil)
    #expect(try await app.round([requested(byAuthors: true)]) == "review sent for this commit and base")
    let second = requested(r2, reviewedBefore: true, byAuthors: true)
    #expect(try await app.round([second]) == nil)
    #expect(try await app.round([second]) == "review sent for this commit and base")
    // Two pushes while it is open, the first one not sent: each commit goes as a commit, and the request is not sent again.
    app.orca = .notRunning
    #expect(try await app.round([requested(r2, head: "b2", reviewedBefore: true, byAuthors: true)]) == nil)
    app.orca = .running
    #expect(try await app.round([requested(r2, head: "c3", reviewedBefore: true, byAuthors: true)]) == nil)
    #expect(app.requests == [nil, stamp2, nil] && app.sent.map(\.headSHA) == ["a1", "a1", "c3"])
}

@MainActor @Test func aReviewThatFailedIsSentAfterItsRequestEnds() async throws {
    let app = try requestApp(authors: ["carol"])
    app.sendError = "status 1: x"
    #expect(try await app.round([requested(head: "b2", reviewedBefore: true, byAuthors: true)]) == nil)
    app.sendError = nil
    // The first pass holds the notice, and the next one knows that no send of it runs.
    #expect(try await app.round([unasked(head: "b2")]) == "review queued, not sent yet")
    #expect(try await app.round([unasked(head: "b2")]) == nil)
    for _ in 0..<2 { #expect(try await app.round([unasked(head: "b2")]) == "review sent for this commit and base") }
    #expect(app.requests == [stamp1, nil] && app.sent.map(\.headSHA) == ["b2", "b2"])
}

@MainActor @Test func aReviewThatFailedIsSentWhenARuleStopsALaterRequest() async throws {
    let app = try requestApp(authors: ["carol"])
    app.sendError = "status 1: x"
    #expect(try await app.round([unasked(head: "a1")]) == nil)
    app.sendError = nil
    var stopped = requested(reviewedBefore: true, byAuthors: true)
    stopped.request?.enoughApprovals = true
    #expect(try await app.round([stopped]) == "review queued, not sent yet")
    #expect(try await app.round([stopped]) == nil)
    for _ in 0..<2 { #expect(try await app.round([stopped]) == "review sent for this commit and base") }
    #expect(app.requests == [nil, nil])
}

@MainActor @Test func aRequestThatEndsDuringARetrySendsNoSecondReview() async throws {
    let app = try requestApp(authors: ["carol"])
    app.sendError = "status 1: x"
    #expect(try await app.round([requested(head: "b2", reviewedBefore: true, byAuthors: true)]) == nil)
    app.sendError = nil
    app.duringSend = { _ = try? await app.pass([unasked(head: "b2")]) }
    await app.sweep.run()
    app.duringSend = {}
    for _ in 0..<2 { #expect(try await app.round([unasked(head: "b2")]) == "review sent for this commit and base") }
    #expect(app.sent.count == 2)
}

@MainActor @Test func aRequestNotSentYetGoesWithTheNewCommit() async throws {
    let app = try requestApp()
    app.orca = .notRunning
    #expect(try await app.round([requested()]) == nil)
    #expect(try await app.round([requested()]) == "review queued, not sent yet")
    #expect(try await app.round([requested(head: "b2")]) == nil)
    app.orca = .running
    await app.sweep.run()
    #expect(app.sent.map(\.headSHA) == ["b2"] && app.requests == [stamp1])
}

@MainActor @Test func aRequestThatFailedKeepsItsTries() async throws {
    let app = try requestApp()
    app.sendError = "status 1: x"
    for _ in 0..<7 { _ = try await app.round([requested()]) }
    #expect(app.sent.count == Events.maxTries)
    #expect(try await app.round([requested()]) == "review not sent after 5 tries")
}

@MainActor @Test func aRequestIsNotSentAfterItsAuthorLeavesTheSecondList() async throws {
    for (authors, sent) in [([], 0), (["carol"], 1)] {
        let app = try requestApp()
        try await app.pass([requested()])
        app.config.approve.requestAuthors = []
        app.config.approve.authors = authors
        await app.sweep.run()
        #expect(app.sent.count == sent)
    }
    // The second list lets only an answer to a request through.
    let app = try requestApp(authors: ["carol"])
    try await app.pass([requested(byAuthors: true)])
    app.config.approve.authors = []
    await app.sweep.run()
    #expect(app.sent.isEmpty)
}
