import Foundation
import Testing
@testable import AutoGitCore

private let t0 = Date(timeIntervalSince1970: 1796637600)  // 2026-12-07T10:00:00Z

/// A new temp folder; the caller removes it.
private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "auto-git-events-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// An approved PR into dev that merges; each test changes what it needs.
private func pr(_ number: Int = 7, repo: String = "acme/widgets") -> PullRequest {
    PullRequest(repo: repo, number: number, title: "Add a widget", url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                base: "dev", isDraft: false, updatedAt: t0, reviewDecision: "APPROVED", approvals: 1, rollupState: "SUCCESS",
                linearKeys: [], headOid: "abc123", mergeStateStatus: "CLEAN", unresolvedThreads: 0, labels: [],
                defaultMergeMethod: "SQUASH", headRef: "dev-user/abc-12-widget", author: "dev-user", approvers: ["reviewer"])
}

/// The payload of `pr()` merged, as `Events.changes` makes it.
private func payload(_ kind: EventKind = .merged, recipient: String = "widgets-team") -> EventPayload {
    EventPayload(kind: kind, recipient: recipient, repo: "acme/widgets", number: 7, title: "Add a widget",
                 url: URL(string: "https://github.com/acme/widgets/pull/7")!, base: "dev", headBranch: "dev-user/abc-12-widget",
                 headSHA: "abc123", mergeCommitSHA: nil, mergeMethod: "squash", author: "dev-user", approvers: ["reviewer"],
                 reasons: [], error: nil, ticket: "ABC-12", at: "2026-12-07T10:00:00Z")
}

private func config(command: [String] = ["/usr/local/bin/notify-agent"], routes: [EventRoute]? = nil,
                    merge: Bool = true) -> ConfigFields {
    var c = ConfigFields()
    c.merge.enabled = merge
    c.events = EventSettings(command: command, routes: routes ?? [EventRoute(repo: "acme/*", recipient: "widgets-team")])
    return c
}

/// One change as a line: what it queues or clears, and the state.
private func line(_ c: EventChange) -> String {
    switch c {
    case .queue(let p, let state): "\(p.kind.rawValue) \(p.repo)#\(p.number): \(state)"
    case .clear(let repo, let number): "clear \(repo)#\(number)"
    }
}

private func queued(_ c: EventChange?) -> EventPayload? {
    if case .queue(let p, _)? = c { return p }
    return nil
}

// MARK: 1. Event from a rule result

@Test func decisionFollowsTheTableOfBlockReasons() {
    var on = MergeSettings()
    on.enabled = true
    func decide(_ settings: MergeSettings? = nil, _ change: (inout PullRequest) -> Void) -> Events.Decision {
        let settings = settings ?? on
        var p = pr()
        change(&p)
        return Events.decision(p, blocks: MergeRules.blocks(p, settings: settings), settings: settings)
    }
    #expect(decide { $0.isDraft = true } == .clear)
    #expect(decide { $0.base = "staging" } == .clear)
    #expect(decide { $0.reviewDecision = "CHANGES_REQUESTED" } == .clear)
    #expect(decide { _ in } == .clear)
    var label = on
    label.requireLabel = "automerge"
    #expect(decide(label) { _ in } == .clear)
    #expect(decide { $0.rollupState = "PENDING" } == .wait)
    #expect(decide { $0.mergeStateStatus = "UNKNOWN" } == .wait)
    #expect(decide { $0.rollupState = "FAILURE" } == .notify([.ciFailing]))
    #expect(decide { $0.rollupState = nil } == .notify([.noChecks]))
    for s in ["BEHIND", "DIRTY", "BLOCKED", "UNSTABLE", "HAS_HOOKS"] {
        #expect(decide { $0.mergeStateStatus = s } == .notify([.mergeState(s)]))
    }
    #expect(decide { $0.unresolvedThreads = 2 } == .notify([.unresolvedThreads(2)]))
    #expect(decide { $0.defaultMergeMethod = "FAST_FORWARD" } == .notify([.unknownMethod("FAST_FORWARD")]))
    #expect(decide { $0.rollupState = "PENDING"; $0.mergeStateStatus = "DIRTY" } == .wait)
}

private let notForAutoMerge: [(String, @Sendable (inout PullRequest, inout MergeSettings) -> Void)] = [
    ("not approved", { p, _ in p.reviewDecision = "REVIEW_REQUIRED" }),
    ("no review rule", { p, _ in p.reviewDecision = nil }),
    ("changes requested", { p, _ in p.reviewDecision = "CHANGES_REQUESTED" }),
    ("another base", { p, _ in p.base = "feature/export" }),
    ("no required label", { _, s in s.requireLabel = "automerge" }),
    ("Auto Merge off", { _, s in s.enabled = false }),
]

@Test(arguments: notForAutoMerge.indices)
func onlyAConflictAndFailingCINotifyForAPRNotForAutoMerge(_ i: Int) {
    let (name, scope) = notForAutoMerge[i]
    func lines(_ change: (inout PullRequest) -> Void) -> [String] {
        var c = config(), p = pr()
        scope(&p, &c.merge)
        change(&p)
        return Events.changes(prs: [p], merges: [], config: c, at: t0).map(line)
    }
    let clear = ["clear acme/widgets#7"]
    #expect(lines { $0.mergeStateStatus = "DIRTY" } == ["blocked acme/widgets#7: blocked abc123 merge_state:DIRTY"], "\(name)")
    #expect(lines { $0.rollupState = "FAILURE" } == ["blocked acme/widgets#7: blocked abc123 ci_failing"], "\(name)")
    #expect(lines { $0.rollupState = "FAILURE"; $0.unresolvedThreads = 2 } == ["blocked acme/widgets#7: blocked abc123 ci_failing"], "\(name)")
    #expect(lines { $0.rollupState = "PENDING"; $0.mergeStateStatus = "DIRTY" } == [], "\(name)")
    #expect(lines { $0.mergeStateStatus = "UNKNOWN" } == [], "\(name)")
    #expect(lines { $0.rollupState = "FAILURE"; $0.mergeStateStatus = "DIRTY"; $0.isDraft = true } == clear, "\(name)")
    #expect(lines { _ in } == clear, "\(name)")
    #expect(lines { $0.rollupState = nil } == clear, "\(name)")
    for s in ["BEHIND", "BLOCKED", "UNSTABLE"] { #expect(lines { $0.mergeStateStatus = s } == clear, "\(name), \(s)") }
    #expect(lines { $0.unresolvedThreads = 2 } == clear, "\(name)")
    #expect(lines { $0.defaultMergeMethod = "FAST_FORWARD" } == clear, "\(name)")
}

@Test func baseLabelNeverNotifies() {
    var c = config()
    c.merge.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "merge-now")]
    var staging = pr(); staging.base = "staging"
    #expect(Events.changes(prs: [staging], merges: [], config: c, at: t0).map(line) == ["clear acme/widgets#7"])
    staging.mergeStateStatus = "DIRTY"
    let without = Events.changes(prs: [staging], merges: [], config: c, at: t0)
    #expect(without.map(line) == ["blocked acme/widgets#7: blocked abc123 merge_state:DIRTY"])
    #expect(queued(without.first)?.reasons == ["merge conflicts"])
    staging.labels = ["merge-now"]
    #expect(Events.changes(prs: [staging], merges: [], config: c, at: t0).map(line) == without.map(line))
}

@Test func pauseAloneDoesNotEmitABlockedEvent() {
    var c = config()
    c.merge.bases.append("staging")
    c.merge.stagingPaused = true
    var staging = pr()
    staging.base = "staging"
    #expect(Events.changes(prs: [staging], merges: [], config: c, at: t0).map(line) == ["clear acme/widgets#7"])
    staging.mergeStateStatus = "BLOCKED"
    let events = Events.changes(prs: [staging], merges: [], config: c, at: t0)
    #expect(queued(events.first)?.reasons == ["blocked by branch protection"])
}

@Test func changesQueueMergesFailuresAndBlockedPRs() throws {
    var failing = pr(8)
    failing.rollupState = "FAILURE"
    var running = pr(9)
    running.rollupState = "PENDING"
    var unapproved = pr(10)
    unapproved.reviewDecision = "REVIEW_REQUIRED"
    var elsewhere = pr(11, repo: "other/tools")
    elsewhere.rollupState = "FAILURE"
    let merged = pr(7), failed = pr(12)
    let prs = [merged, failing, running, unapproved, elsewhere, failed]
    let merges: [(PullRequest, error: String?)] = [(merged, nil), (failed, "status 1: Pull request is not mergeable")]

    let out = Events.changes(prs: prs, merges: merges, config: config(), at: t0)
    #expect(out.map(line) == [
        "merged acme/widgets#7: merged",
        "merge_failed acme/widgets#12: merge_failed abc123 status 1: Pull request is not mergeable",
        "blocked acme/widgets#8: blocked abc123 ci_failing",
        "clear acme/widgets#10",
    ])
    let f = try #require(queued(out[1])), b = try #require(queued(out[2]))
    #expect(queued(out[0]) == payload())
    #expect(f.error == "status 1: Pull request is not mergeable" && f.reasons.isEmpty && f.mergeCommitSHA == nil)
    #expect(b.reasons == ["CI failing"] && b.error == nil)
    let gadgets = config(routes: [EventRoute(repo: "acme/gadgets", recipient: "gadgets-team")])
    #expect(Events.changes(prs: prs, merges: merges, config: gadgets, at: t0).map(line) == ["clear acme/widgets#10"])
    #expect(Events.changes(prs: prs, merges: merges, config: config(command: []), at: t0).isEmpty)
    #expect(Events.changes(prs: prs, merges: merges, config: config(merge: false), at: t0).map(line) == [
        "merged acme/widgets#7: merged",
        "merge_failed acme/widgets#12: merge_failed abc123 status 1: Pull request is not mergeable",
        "blocked acme/widgets#8: blocked abc123 ci_failing",
        "clear acme/widgets#10",
    ])
}

@Test func payloadTakesTheTicketFromTheBranchThenTheTitle() throws {
    func merged(_ change: (inout PullRequest) -> Void) throws -> EventPayload {
        var p = pr()
        change(&p)
        return try #require(queued(Events.changes(prs: [], merges: [(p, nil)], config: config(), at: t0).first))
    }
    #expect(try merged { $0.title = "XYZ-3 Add a widget" }.ticket == "ABC-12")
    let stored = try merged { $0.title = "XYZ-3 Add a widget"; $0.headRef = ""; $0.author = ""; $0.approvers = [] }
    #expect(stored.ticket == "XYZ-3" && stored.headBranch == nil && stored.author == nil && stored.approvers.isEmpty)
    #expect(try merged { $0.headRef = "" }.ticket == nil)
}

// MARK: 2. Once per state

/// A record in a temp folder, and a pass: its changes, then a send of each pending notice. `pass` returns the count sent.
private final class Record {
    let dir: URL
    let store: ActionStore

    init() throws {
        dir = try tempDir()
        store = try ActionStore(path: dir.appending(path: "auto-git.sqlite"))
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func apply(_ prs: [PullRequest], merges: [(PullRequest, error: String?)] = []) throws {
        for c in Events.changes(prs: prs, merges: merges, config: config(), at: t0) { try store.apply(c, at: t0) }
    }

    func pass(_ prs: [PullRequest], merges: [(PullRequest, error: String?)] = []) throws -> Int {
        try apply(prs, merges: merges)
        let pending = try store.pendingEvents()
        for e in pending { try store.eventSent(e, at: t0) }
        return pending.count
    }
}

@Test func theSameStateTwiceSendsOnceAndNewReasonsSendAgain() throws {
    let r = try Record()
    var p = pr()
    p.unresolvedThreads = 2
    #expect(try r.pass([p]) == 1)
    #expect(try r.pass([p]) == 0)
    p.unresolvedThreads = 1
    #expect(try r.pass([p]) == 0)
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 1)
}

@Test func workInProgressKeepsTheStoredState() throws {
    let r = try Record()
    var p = pr()
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 1)
    p.rollupState = "PENDING"
    p.mergeStateStatus = "UNKNOWN"
    #expect(try r.pass([p]) == 0)
    p.rollupState = "SUCCESS"
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 0)
}

@Test func aRerunOfCINextToAnotherReasonSendsOnce() throws {
    let r = try Record()
    var p = pr()
    p.unresolvedThreads = 1
    var sent = 0
    for ci in ["FAILURE", "PENDING", "FAILURE"] {
        p.rollupState = ci
        sent += try r.pass([p])
    }
    #expect(sent == 1)
}

@Test func aMergeStateThatGitHubComputesAgainSendsOnce() throws {
    let r = try Record()
    var p = pr()
    p.rollupState = "FAILURE"
    var sent = 0
    for state in ["DIRTY", "UNKNOWN", "DIRTY"] {
        p.mergeStateStatus = state
        sent += try r.pass([p])
    }
    #expect(sent == 1)
}

@Test func blockedThenClearedThenBlockedSendsAgain() throws {
    let r = try Record()
    var p = pr()
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 1)
    p.mergeStateStatus = "CLEAN"
    #expect(try r.pass([p]) == 0)
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 1)
}

@Test func aFaultOnALaterCommitSendsAgain() throws {
    let r = try Record()
    var p = pr()
    p.reviewDecision = "REVIEW_REQUIRED"
    var sent: [Int] = []
    for (head, ci) in [("abc123", "FAILURE"), ("def456", "PENDING"), ("def456", "SUCCESS"), ("fed789", "FAILURE")] {
        (p.headOid, p.rollupState) = (head, ci)
        sent.append(try r.pass([p]))
    }
    #expect(sent == [1, 0, 0, 1])
}

@Test func aConflictWaitsForCIAndARerunIsNotANewState() throws {
    let r = try Record()
    var p = pr()
    p.reviewDecision = "REVIEW_REQUIRED"
    p.mergeStateStatus = "DIRTY"
    var sent: [Int] = []
    for ci in ["PENDING", "FAILURE", "PENDING", "FAILURE"] {
        p.rollupState = ci
        sent.append(try r.pass([p]))
    }
    #expect(sent == [0, 1, 0, 0])
}

@Test func anApprovalSendsOnlyANewReason() throws {
    let r = try Record()
    var p = pr()
    p.reviewDecision = "REVIEW_REQUIRED"
    p.rollupState = "FAILURE"
    p.mergeStateStatus = "BLOCKED"
    #expect(try r.pass([p]) == 1)
    p.reviewDecision = "APPROVED"
    #expect(try r.pass([p]) == 0)
    p.unresolvedThreads = 1
    #expect(try r.pass([p]) == 1)
}

@Test func aDraftSendsNothingAndClears() throws {
    let r = try Record()
    var p = pr()
    p.reviewDecision = "REVIEW_REQUIRED"
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 1)
    p.isDraft = true
    #expect(try r.pass([p]) == 0)
    p.isDraft = false
    #expect(try r.pass([p]) == 1)
}

@Test func aMergedStateIsFinal() throws {
    let r = try Record()
    let merged = pr()
    #expect(try r.pass([], merges: [(merged, nil)]) == 1)
    var p = pr()
    p.mergeStateStatus = "DIRTY"
    #expect(try r.pass([p]) == 0)
    p.mergeStateStatus = "CLEAN"
    #expect(try r.pass([p]) == 0)
    let again = try #require(Events.changes(prs: [], merges: [(merged, nil)], config: config(), at: t0).first)
    #expect(try !r.store.apply(again, at: t0))
}

@Test func aClearKeepsAFailedMergeNotice() throws {
    let r = try Record()
    try r.apply([], merges: [(pr(), "status 1: not mergeable")])
    var p = pr()
    p.reviewDecision = "REVIEW_REQUIRED"
    #expect(try r.pass([p]) == 1)
}

@Test func aPRThatIsNoLongerOpenLosesItsBlockedNotice() throws {
    let r = try Record()
    var p = pr()
    p.mergeStateStatus = "DIRTY"
    try r.apply([p])
    try r.apply([], merges: [(pr(9), "status 1: not mergeable")])
    try r.store.clearBlockedEvents(open: [])
    #expect(try r.store.pendingEvents().map(\.payload.kind) == [.mergeFailed])
}

@Test func aLateResultDoesNotMarkTheSameStateQueuedAgain() throws {
    let r = try Record()
    var p = pr()
    p.mergeStateStatus = "DIRTY"
    try r.apply([p])
    let old = try #require(try r.store.pendingEvents().first)
    try r.store.apply(.clear(repo: p.repo, number: p.number), at: t0)
    for c in Events.changes(prs: [p], merges: [], config: config(), at: t0) { try r.store.apply(c, at: t0 + 60) }
    try r.store.eventSent(old, at: t0)
    #expect(try r.store.eventFailed(old, error: "late", at: t0) == 0)
    #expect(try r.store.pendingEvents().map(\.state) == [old.state])
}

@Test func aLateResultDoesNotMarkANewerState() throws {
    let r = try Record()
    var q = pr(8)
    q.rollupState = "FAILURE"
    try r.apply([q])
    let old = try #require(try r.store.pendingEvents().first)
    q.rollupState = nil
    try r.apply([q])
    try r.store.eventSent(old, at: t0)
    #expect(try r.store.eventFailed(old, error: "late", at: t0) == 0)
    let newer = try #require(try r.store.pendingEvents().first)
    #expect(newer.state == "blocked abc123 no_checks" && newer.tries == 0)
}

@Test func aNoticeThatFailedFiveTimesIsNotPending() throws {
    let r = try Record()
    var q = pr(8)
    q.rollupState = nil
    try r.apply([q])
    let e = try #require(try r.store.pendingEvents().first)
    #expect(try (1...Events.maxTries).map { _ in try r.store.eventFailed(e, error: "status 1: offline", at: t0) } == [1, 2, 3, 4, 5])
    #expect(try r.store.pendingEvents().isEmpty)
}

@Test func aTryStoresThePayloadThatItSent() throws {
    let r = try Record()
    var q = pr(8)
    q.rollupState = nil
    try r.apply([q])
    let e = try #require(try r.store.pendingEvents().first)
    var p = e.payload
    p.recipient = "bot:New"
    _ = try r.store.eventFailed(e, payload: p, error: "status 1: offline", at: t0)
    #expect(try r.store.pendingEvents().first?.payload.recipient == "bot:New")
    let again = try #require(try r.store.pendingEvents().first)
    _ = try r.store.eventFailed(again, error: "status 1: offline", at: t0 + 1)
    #expect(try r.store.pendingEvents().first?.payload.recipient == "bot:New")
}

// MARK: 3. Routes

@Test func routesMatchRepoOwnerCaseAndBase() {
    let e = EventSettings(routes: [
        EventRoute(repo: "acme/widgets", base: "staging", recipient: "release-team"),
        EventRoute(repo: "Acme/*", recipient: "widgets-team"),
        EventRoute(repo: "other/tools", recipient: "tools-team"),
    ])
    #expect(e.recipient(repo: "acme/widgets", base: "staging", kind: .merged) == "release-team")
    #expect(e.recipient(repo: "acme/widgets", base: "dev", kind: .merged) == "widgets-team")
    #expect(e.recipient(repo: "ACME/gadgets", base: "dev", kind: .merged) == "widgets-team")
    #expect(e.recipient(repo: "Other/Tools", base: "main", kind: .merged) == "tools-team")
    #expect(e.recipient(repo: "acme-labs/widgets", base: "dev", kind: .merged) == nil)
    #expect(e.recipient(repo: "other/tools-2", base: "dev", kind: .merged) == nil)
    let first = EventSettings(routes: [EventRoute(repo: "acme/*", recipient: "a"), EventRoute(repo: "acme/widgets", recipient: "b")])
    #expect(first.recipient(repo: "acme/widgets", base: "dev", kind: .merged) == "a")
}

@Test func anOffRouteOrAKindItDoesNotSendGivesNoNotice() {
    let fallback = EventRoute(repo: "acme/widgets", recipient: "fallback")
    var dirty = pr()
    dirty.mergeStateStatus = "DIRTY"
    func changes(_ route: EventRoute) -> [String] {
        Events.changes(prs: [dirty], merges: [(pr(8), nil)], config: config(routes: [route, fallback]), at: t0).map(line)
    }
    #expect(changes(EventRoute(repo: "acme/*", recipient: "a")) == ["merged acme/widgets#8: merged", "blocked acme/widgets#7: blocked abc123 merge_state:DIRTY"])
    // Off: no notice, and the later route does not take the PR.
    #expect(changes(EventRoute(repo: "acme/*", recipient: "a", enabled: false)) == [])
    #expect(changes(EventRoute(repo: "acme/*", recipient: "a", events: [.blocked])) == ["blocked acme/widgets#7: blocked abc123 merge_state:DIRTY"])
}

// MARK: 3b. Orca

@Test func theEventProgramRunsWithNoOrcaVariables() async {
    #expect(Events.environment(["ORCA_AGENT_SESSION_ID": "7a6c", "ORCA_X": "1", "PATH": "/bin", "MY_ORCA_X": "2"])
            == ["PATH": "/bin", "MY_ORCA_X": "2"])
    #expect(await Events.send(payload(), command: ["/bin/sh", "-c", #"test -z "$ORCA_AGENT_SESSION_ID""#],
                              env: ["ORCA_AGENT_SESSION_ID": "7a6c", "PATH": "/bin"]) == nil)
}

@Test func orcaStatusRunsOnlyWithTheAppAndTheRuntime() {
    func running(_ json: String) -> Bool { Orca.isRunning(status: Data(json.utf8)) }
    #expect(running(#"{"ok":true,"result":{"app":{"running":true,"pid":1},"runtime":{"reachable":true}}}"#))
    #expect(!running(#"{"ok":true,"result":{"app":{"running":false},"runtime":{"reachable":true}}}"#))
    #expect(!running(#"{"ok":true,"result":{"app":{"running":true},"runtime":{"reachable":false}}}"#))
    #expect(!running(#"{"ok":false,"error":"no runtime"}"#))
    #expect(!running("not json"))
    #expect(Orca.isOrca([Orca.program, "orchestration", "send"]))
    #expect(!Orca.isOrca(["/usr/local/bin/notify-agent"]) && !Orca.isOrca([]))
}

@Test func orcaStateFromAFakeProgram() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    func program(_ body: String) throws -> String {
        let path = dir.appending(path: "orca-\(UUID().uuidString)").path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }
    #expect(await Orca.state(program: try program(#"echo '{"result":{"app":{"running":true},"runtime":{"reachable":true}}}'"#), env: nil) == .running)
    #expect(await Orca.state(program: try program(#"echo '{"result":{"app":{"running":false}}}'"#), env: nil) == .notRunning)
    #expect(await Orca.state(program: try program("exit 1"), env: nil) == .notRunning)
    #expect(await Orca.state(program: dir.appending(path: "missing").path, env: nil) == .notInstalled)
}

@Test func pruneKeepsANoticeThatWaits() throws {
    let r = try Record()
    try r.apply([], merges: [(pr(1), nil), (pr(2), nil), (pr(3), nil)])
    let pending = try r.store.pendingEvents()
    try r.store.eventSent(pending[1], at: t0)
    for _ in 1...Events.maxTries { _ = try r.store.eventFailed(pending[2], error: "status 1: offline", at: t0) }
    try r.store.prune(now: t0 + 100 * 86_400)
    #expect(try r.store.pendingEvents().map(\.number) == [1])
    try r.store.eventSent(pending[0], at: t0)
    try r.store.prune(now: t0 + 100 * 86_400)
    #expect(try r.store.eventFailed(pending[0], error: "late", at: t0) == 0)
}

// MARK: 4. Placeholders

@Test func placeholdersAreReplacedInsideAnyArgument() {
    let command = ["/usr/local/bin/notify-agent", "send", "--to", "{recipient}", "--subject", "{kind}: {repo}#{number}",
                   "--body-file", "-", "{title}"]
    #expect(Events.arguments(command, payload(.mergeFailed)) == [
        "/usr/local/bin/notify-agent", "send", "--to", "widgets-team", "--subject", "merge_failed: acme/widgets#7",
        "--body-file", "-", "{title}",
    ])
    #expect(Events.arguments(["{recipient}"], payload(recipient: "{kind}")) == ["{kind}"])
}

// MARK: 5. A real child process

@Test func sendGivesTheWholePayloadOnStdinWithNoShell() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    var p = payload()
    p.title = "a \"b\" 'c' $HOME `d` \n e"
    #expect(await Events.send(p, command: ["/usr/bin/tee", dir.path + "/{kind}-{number}.json"], env: nil) == nil)
    let data = try Data(contentsOf: dir.appending(path: "merged-7.json"))
    #expect(try JSONDecoder().decode(EventPayload.self, from: data) == p)
    #expect(String(decoding: data, as: UTF8.self).contains(#""merge_commit_sha":null"#))
    #expect(await Events.send(p, command: ["/bin/sh", "-c", "echo no such recipient >&2; exit 3"], env: nil)
            == "status 3: no such recipient")
    // A child that exits without reading stdin.
    #expect(await Events.send(p, command: ["/usr/bin/false"], env: nil) == "status 1: ")
    #expect(await Events.send(p, command: ["/bin/sleep", "5"], env: nil, timeout: .seconds(1))
            == "sleep did not answer in 1 s and was stopped.")
}

@Test func theExitDecidesWhenABackgroundChildHoldsTheOutput() async {
    let start = ContinuousClock.now
    #expect(await Events.send(payload(), command: ["/bin/sh", "-c", "sleep 10 & echo sent"], env: nil, timeout: .seconds(5)) == nil)
    #expect(ContinuousClock.now - start < .seconds(4))
}

@Test func aLargeOutputArrivesWhole() async throws {
    let r = try await Shell.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero | tr '\\0' a; echo done >&2"])
    #expect(r.status == 0 && r.out.utf8.count == 3_000_000 && r.err == "done\n")
}

@Test func aCommandThatIgnoresSIGTERMIsKilled() async {
    let start = ContinuousClock.now
    #expect(await Events.send(payload(), command: ["/bin/sh", "-c", "trap '' TERM; sleep 10"], env: nil, timeout: .seconds(1))
            == "sh did not answer in 1 s and was stopped.")
    #expect(ContinuousClock.now - start < .seconds(7))
}

private func openPipes() -> Int {
    (0..<getdtablesize()).count { fd in
        var s = stat()
        return fstat(fd, &s) == 0 && s.st_mode & S_IFMT == S_IFIFO
    }
}

@Test func aProgramThatCannotStartLeavesNoOpenPipe() async throws {
    let before = openPipes()
    for _ in 0..<20 { await #expect(throws: (any Error).self) { try await Shell.run("/no/such/program", [], input: Data("x".utf8)) } }
    // Foundation frees a failed Process a moment later. Other tests can have a few pipes open.
    let end = ContinuousClock.now + .seconds(5)
    while openPipes() >= before + 20, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
    #expect(openPipes() < before + 20)
}

@Test(arguments: ["exec sleep 30", "trap '' TERM; while :; do sleep 0.2; done"])
func aCancelledCallStopsItsProgram(script: String) async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "shell-pid-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let call = Task { try await Shell.run("/bin/sh", ["-c", "echo $$ > '\(file.path)'; \(script)"], timeout: .seconds(20)) }
    var pid: pid_t?
    while pid == nil {
        try await Task.sleep(for: .milliseconds(20))
        pid = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    let start = ContinuousClock.now
    call.cancel()
    await #expect(throws: CancellationError.self) { try await call.value }
    // Not the time limit of 20 s: the cancel ends the program, after 2 s when it ignores SIGTERM.
    #expect(ContinuousClock.now - start < .seconds(10))
    #expect(kill(try #require(pid), 0) == -1)
}

/// The program ends well after its time limit came, as a merge that is done at that moment.
@Test func aProgramThatEndsWellAtTheTimeLimitCounts() async throws {
    let r = try await Shell.run("/bin/sh", ["-c", "trap 'echo done; exit 0' TERM; while :; do sleep 0.1; done"], timeout: .seconds(1))
    #expect(r.status == 0 && r.out == "done\n")
}

// MARK: 6. Config

@Test func configReadsTheEventsSectionAndASaveKeepsIt() throws {
    let text = """
    {"events": {"command": ["/usr/local/bin/notify-agent", "send", "--to", "{recipient}",
                            "--subject", "{kind}: {repo}#{number}", "--body-file", "-"],
                "routes": [{"repo": "acme/widgets", "base": "staging", "recipient": "release-team"},
                           {"repo": "acme/*", "recipient": "widgets-team"}]},
     "interval_minutes": 5}
    """
    let doc = try ConfigDocument(data: Data(text.utf8))
    let events = EventSettings(
        command: ["/usr/local/bin/notify-agent", "send", "--to", "{recipient}", "--subject", "{kind}: {repo}#{number}",
                  "--body-file", "-"],
        routes: [EventRoute(repo: "acme/widgets", base: "staging", recipient: "release-team"),
                 EventRoute(repo: "acme/*", recipient: "widgets-team")])
    #expect(doc.fields.events == events)
    #expect(ConfigFields().events == EventSettings())
    var fields = doc.fields
    fields.intervalMinutes = 15
    let saved = try doc.dictionary(with: fields)
    #expect(try ConfigDocument(dictionary: saved).fields.events == events)
}

@Test func aSaveWritesTheRoutesAndKeepsUnknownKeysOfTheSection() throws {
    let doc = try ConfigDocument(dictionary: ["events": ["routes": [["repo": "acme/*", "recipient": "bot:A"]], "note": "mine"]])
    var fields = doc.fields
    fields.events.command = Orca.command
    fields.events.routes.append(EventRoute(repo: "acme-labs/*", recipient: "bot:B", enabled: false, events: [.merged]))
    let saved = try #require(try doc.dictionary(with: fields)["events"] as? [String: Any])
    #expect(saved["note"] as? String == "mine")
    #expect(saved["command"] as? [String] == Orca.command)
    let routes = try #require(saved["routes"] as? [[String: Any]])
    #expect(NSArray(array: routes).isEqual(to: [
        ["repo": "acme/*", "recipient": "bot:A", "enabled": true, "events": ["merged", "blocked", "merge_failed"]],
        ["repo": "acme-labs/*", "recipient": "bot:B", "enabled": false, "events": ["merged"]],
    ]))
    #expect(try ConfigDocument(dictionary: ["events": saved]).fields.events == fields.events)
    fields.events.routes[0].recipient = " "
    #expect(throws: ConfigError.invalidEvents("events.routes[0].recipient is empty.")) { try doc.dictionary(with: fields) }
}

/// A route by hand has a key that Rounds does not know. It stays when another route goes, and comes back with its own route.
@Test func aRouteKeepsItsUnknownKeysThroughEachSave() throws {
    let web: [String: Any] = ["repo": "acme/web", "base": "dev", "recipient": "bot:A", "enabled": true, "events": ["merged"], "note": ["by": "noa", "n": 2] as [String: Any]]
    let all: [String: Any] = ["repo": "acme/*", "recipient": "bot:B", "enabled": false, "events": ["blocked"], "team": "web"]
    func routes(_ d: ConfigDocument) -> NSArray { (d.raw["events"] as? [String: Any])?["routes"] as? NSArray ?? [] }
    func save(_ d: ConfigDocument, _ change: (inout [EventRoute]) -> Void) throws -> ConfigDocument {
        var f = d.fields
        change(&f.events.routes)
        return try ConfigDocument(dictionary: d.dictionary(with: f))
    }
    let first = try ConfigDocument(dictionary: ["events": ["routes": [web, all]]])
    #expect(routes(try save(first) { $0[1].enabled = true }).isEqual(to: [web, all.merging(["enabled": true]) { $1 }]))
    let gone = try save(first) { $0.remove(at: 0) }
    #expect(routes(gone).isEqual(to: [all]))
    #expect(routes(try save(gone) { $0 = first.fields.events.routes }).isEqual(to: [web, all]))
    // A known key wins over a stored one.
    #expect(routes(try save(first) { ($0[0].base, $0[0].recipient) = (nil, "bot:C") }).firstObject as? NSDictionary
        == web.merging(["recipient": "bot:C"]) { $1 }.filter { $0.key != "base" } as NSDictionary)
}

// MARK: 7. The Workflow page

@Test func orcaBotListIsReadDefensively() {
    let json = #"{"ok":true,"result":{"bots":[{"name":"Tiga","specialty":"The agent that manages other agents.","x":1},{"name":"Emma"},{"specialty":"no name"}]}}"#
    #expect(Orca.bots(Data(json.utf8)) == [Orca.Bot(name: "Tiga", specialty: "The agent that manages other agents."),
                                           Orca.Bot(name: "Emma", specialty: "")])
    #expect(Orca.bots(Data(#"{"ok":false}"#.utf8)).isEmpty)
    #expect(Orca.bots(Data("nope".utf8)).isEmpty)
    #expect(Orca.Bot(name: "Tiga", specialty: "").recipient == "bot:Tiga")
}

@Test func eachRouteShowsTheStatusOfItsNotices() throws {
    let r = try Record()
    let routes = [EventRoute(repo: "acme/widgets", base: "staging", recipient: "bot:Release"), EventRoute(repo: "acme/*", recipient: "bot:A"),
                  EventRoute(repo: "other/*", recipient: "bot:B", enabled: false)]
    func status(_ i: Int, orcaWaits: Bool = false, test: RouteStatus? = nil) throws -> RouteStatus {
        Events.status(of: i, routes: routes, notices: try r.store.eventNotices(), orcaWaits: orcaWaits, test: test)
    }
    #expect(try status(1) == .none)
    #expect(try status(2) == .off(owner: "other"))
    try r.apply([], merges: [(pr(1), nil), (pr(2), nil)])
    var staging = pr(3)
    staging.base = "staging"
    try r.apply([], merges: [(staging, nil)])
    #expect(try status(1, orcaWaits: true) == .waiting(count: 2))
    let pending = try r.store.pendingEvents()
    try r.store.eventSent(pending[0], at: t0 + 60)
    #expect(try status(1) == .sent(at: t0 + 60, kind: .merged, ref: "acme/widgets#1"))
    _ = try r.store.eventFailed(pending[1], error: "status 1: There is no bot named A.\nmore", at: t0 + 120)
    let failed = try status(1)
    #expect(failed == .failed(at: t0 + 120, kind: .merged, ref: "acme/widgets#2", error: "status 1: There is no bot named A.\nmore", tries: 1))
    #expect(failed.text { _ in "" } == "Not sent: merged acme/widgets#2. status 1: There is no bot named A. Try 1 of 5.")
    // The PR into staging is the first route's.
    #expect(try status(0, orcaWaits: true) == .waiting(count: 1))
    #expect(try status(1, test: .test(at: t0 + 180, error: nil)) == .test(at: t0 + 180, error: nil))
    #expect(try status(1, test: .test(at: t0, error: nil)) == failed)
    try r.store.resetTries(Events.notices(of: 1, routes: routes, try r.store.eventNotices()))
    #expect(try r.store.pendingEvents().map(\.number) == [3, 2])
    #expect(try status(1) == .sent(at: t0 + 60, kind: .merged, ref: "acme/widgets#1"))
    // A send after a failure of another PR is the newer status.
    _ = try r.store.eventFailed(try #require(try r.store.pendingEvents().first { $0.number == 2 }), error: "status 1: down", at: t0 + 240)
    try r.store.eventSent(try #require(try r.store.pendingEvents().first { $0.number == 3 }), at: t0 + 300)
    #expect(try status(0) == .sent(at: t0 + 300, kind: .merged, ref: "acme/widgets#3"))
    #expect(try status(1) == .failed(at: t0 + 240, kind: .merged, ref: "acme/widgets#2", error: "status 1: down", tries: 1))
}

@Test func statusLinesSayWhatTheRowShows() {
    let when: (Date) -> String = { _ in "today 13:20" }
    #expect(RouteStatus.off(owner: "HenryQW").text(when: when) == "Off: no notices for HenryQW.")
    #expect(RouteStatus.waiting(count: 1).text(when: when) == "Waiting for Orca: 1 notice. They send when Orca opens.")
    #expect(RouteStatus.sent(at: t0, kind: .mergeFailed, ref: "acme/api#4").text(when: when) == "Sent today 13:20: merge failed acme/api#4")
    #expect(RouteStatus.failed(at: t0, kind: .blocked, ref: "acme/api#4", error: "no bot", tries: 5).text(when: when)
            == "Not sent: blocked acme/api#4. no bot. Try 5 of 5, no more tries.")
    #expect(RouteStatus.test(at: t0, error: "status 2: refused\nmore").text(when: when) == "Test not sent: status 2: refused.")
    #expect(RouteStatus.none.text(when: when) == nil)
    #expect(EventRoute(repo: "acme/widgets", base: "dev", recipient: "x").name == "acme/widgets, base dev")
}

@Test func aTestNoticeHasKindTestAndTheRouteRecipient() throws {
    let p = EventPayload.test(EventRoute(repo: "acme/*", recipient: "bot:A"), at: t0)
    let json = try #require(try JSONSerialization.jsonObject(with: try p.json()) as? [String: Any])
    #expect(json["kind"] as? String == "test" && json["recipient"] as? String == "bot:A" && json["repo"] as? String == "acme/*")
    #expect(Events.arguments(Orca.command, p).contains("Rounds test: acme/*#0"))
}

@Test func anOldRouteReadsAsOnWithEveryKind() throws {
    let doc = try ConfigDocument(dictionary: ["events": ["routes": [
        ["repo": "SleekFlow/*", "recipient": "bot:SleekFlow"],
        ["repo": "HenryQW/*", "recipient": "bot:Carrot", "enabled": false, "events": ["merged"]],
    ]]])
    #expect(doc.fields.events.routes == [
        EventRoute(repo: "SleekFlow/*", recipient: "bot:SleekFlow", enabled: true, events: [.merged, .blocked, .mergeFailed]),
        EventRoute(repo: "HenryQW/*", recipient: "bot:Carrot", enabled: false, events: [.merged]),
    ])
}

@Test func invalidEventsAreErrors() {
    let cases: [(String, ConfigError)] = [
        (#"{"events": []}"#, .wrongType("events")),
        (#"{"events": {"command": "/usr/local/bin/notify-agent"}}"#, .wrongType("events.command")),
        (#"{"events": {"command": ["/usr/local/bin/notify-agent", 1]}}"#, .wrongType("events.command")),
        (#"{"events": {"routes": {}}}"#, .wrongType("events.routes")),
        (#"{"events": {"routes": [{"repo": 1, "recipient": "x"}]}}"#, .wrongType("events.routes[0].repo")),
        (#"{"events": {"routes": [{"repo": "acme/widgets", "base": 1, "recipient": "x"}]}}"#, .wrongType("events.routes[0].base")),
        (#"{"events": {"command": ["notify-agent", "send"]}}"#,
         .invalidEvents(#"events.command starts with "notify-agent"; the first item must be the absolute path of a program."#)),
        (#"{"events": {"routes": [{"repo": "acme/*", "recipient": "x"}, {"repo": "acme", "recipient": "x"}]}}"#,
         .invalidEvents(#"events.routes[1].repo "acme" is not owner/name or owner/*."#)),
        (#"{"events": {"routes": [{"repo": "*/widgets", "recipient": "x"}]}}"#,
         .invalidEvents(#"events.routes[0].repo "*/widgets" is not owner/name or owner/*."#)),
        (#"{"events": {"routes": [{"repo": "acme/widgets/x", "recipient": "x"}]}}"#,
         .invalidEvents(#"events.routes[0].repo "acme/widgets/x" is not owner/name or owner/*."#)),
        (#"{"events": {"routes": [{"repo": "acme/widgets", "recipient": " "}]}}"#,
         .invalidEvents("events.routes[0].recipient is empty.")),
        (#"{"events": {"routes": [{"repo": "acme/widgets"}]}}"#, .invalidEvents("events.routes[0].recipient is empty.")),
        (#"{"events": {"routes": [{"repo": "acme/*", "recipient": "x", "enabled": "yes"}]}}"#, .wrongType("events.routes[0].enabled")),
        (#"{"events": {"routes": [{"repo": "acme/*", "recipient": "x", "events": ["merged", "test"]}]}}"#,
         .invalidEvents(#"events.routes[0].events has "test"; use merged, blocked or merge_failed."#)),
    ]
    for (text, error) in cases {
        #expect(throws: error) { try ConfigDocument(data: Data(text.utf8)) }
    }
}

// MARK: 8. Last Call

@Test func lastCallHasTheNoticesWithNoMoreTriesLessTheDismissedOnes() throws {
    let r = try Record()
    try r.apply([], merges: [(pr(1), nil), (pr(2), nil), (pr(3), nil)])
    func fail(_ number: Int, _ times: Int, error: String = "status 1: no bot named A\nmore", at: Date) throws {
        for _ in 1...times {
            _ = try r.store.eventFailed(try #require(try r.store.pendingEvents().first { $0.number == number }), error: error, at: at)
        }
    }
    try fail(1, Events.maxTries - 1, at: t0)
    try fail(2, Events.maxTries, at: t0 + 60)
    try fail(3, Events.maxTries, error: "status 1: no bot named A", at: t0 + 120)
    var all = try r.store.eventNotices()
    #expect(Events.failed(all, dismissed: []).map(\.number) == [3, 2])
    let second = try #require(all.first { $0.number == 2 })
    #expect(second.lastCallTitle == "Bot not told: acme/widgets#2 merged")
    #expect(second.lastCallDetail == "widgets-team: status 1: no bot named A. 5 of 5 tries.")
    let dismissed: Set = [second.id, "gone/repo#9 merged"]
    #expect(Events.failed(all, dismissed: dismissed).map(\.number) == [3])
    #expect(Events.keptDismissals(dismissed, notices: all) == [second.id])
    try r.store.resetTries([second])
    all = try r.store.eventNotices()
    #expect(Events.keptDismissals(dismissed, notices: all).isEmpty)
    #expect(Events.failed(all, dismissed: dismissed).map(\.number) == [3])
}

// MARK: 9. The review notice

private func theirs(_ number: Int = 9, head: String = "c0ffee", title: String = "ABC-3 Add an export", rollup: String = "SUCCESS", base: String = "dev",
                    branch: String = "alice/export") -> ApproveCandidate {
    ApproveCandidate(number: number, url: URL(string: "https://github.com/acme/api/pull/\(number)")!, repo: "acme/api", author: "alice",
                     isDraft: false, base: base, headOid: head, headRef: branch, rollupState: rollup, title: title)
}

private func reviewConfig(command: [String] = Orca.command) -> ConfigFields {
    var c = config(command: command)
    c.approve.authors = ["alice"]
    c.approve.reviewer = "bot:Checker"
    return c
}

private func review(_ pr: ApproveCandidate = theirs(), reasons: [String] = [], command: [String] = Orca.command) -> EventChange {
    Events.review(pr, reviewer: "bot:Checker", reasons: reasons, config: reviewConfig(command: command), at: t0)
}

extension Record {
    /// One pass with a reviewer, as the app runs it. Returns the heads that it queued.
    func reviewPass(_ prs: [ApproveCandidate], send: Bool = false, sending: String? = nil) throws -> [String] {
        let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: prs)
        var heads: [String] = []
        for case .review(let pr, _, let reasons, _) in try store.plan(snap, config: reviewConfig()) {
            try store.apply(review(pr, reasons: reasons), at: t0)
            heads.append(pr.headOid)
        }
        try store.keepReviews(Events.reviewIDs(Pass.plan(snap, config: reviewConfig())), sending: sending)
        if send { for e in try store.pendingEvents() { try store.eventSent(e, at: t0) } }
        return heads
    }

    func fail(times: Int) throws {
        for _ in 0..<times { _ = try store.eventFailed(try #require(try store.eventNotices().first), error: "x", at: t0) }
    }
}

@Test func theReviewPayloadIsTheContract() throws {
    let p = try #require(queued(review(reasons: ["changes db/1.sql"])))
    #expect(String(decoding: try p.json(), as: UTF8.self) == #"{"approvers":[],"at":"2026-12-07T10:00:00Z","author":"alice","base":"dev","error":null,"head_branch":"alice/export","head_sha":"c0ffee","kind":"review","merge_commit_sha":null,"merge_method":null,"number":9,"reasons":["changes db/1.sql"],"recipient":"bot:Checker","repo":"acme/api","schema_version":1,"ticket":"ABC-3","title":"ABC-3 Add an export","url":"https://github.com/acme/api/pull/9"}"#)
    #expect(try JSONDecoder().decode(EventPayload.self, from: p.json()) == p)
    #expect(queued(review(theirs(branch: "")))?.headBranch == nil)
}

@Test func theMergedPayloadIsAsBefore() throws {
    #expect(String(decoding: try payload().json(), as: UTF8.self) == #"{"approvers":["reviewer"],"at":"2026-12-07T10:00:00Z","author":"dev-user","base":"dev","error":null,"head_branch":"dev-user/abc-12-widget","head_sha":"abc123","kind":"merged","merge_commit_sha":null,"merge_method":"squash","number":7,"reasons":[],"recipient":"widgets-team","repo":"acme/widgets","schema_version":1,"ticket":"ABC-12","title":"Add a widget","url":"https://github.com/acme/widgets/pull/7"}"#)
}

@Test func onlyAReviewThroughOrcaOpensANewChat() throws {
    let p = try #require(queued(review()))
    let command = [Orca.program, "send", "--to", "{recipient}", "--subject", "Rounds {kind}: {repo}#{number}"]
    #expect(Events.arguments(command, p) == [Orca.program, "send", "--to", "bot:Checker", "--subject", "Rounds review: acme/api#9", "--chat", "new"])
    #expect(Events.arguments(command, payload()) == [Orca.program, "send", "--to", "widgets-team", "--subject", "Rounds merged: acme/widgets#7"])
    #expect(Events.arguments(["/usr/local/bin/notify-agent", "{recipient}"], p) == ["/usr/local/bin/notify-agent", "bot:Checker"])
    #expect(Events.arguments(Orca.command, p).suffix(2) == ["--chat", "new"] && !Orca.command.contains("--chat"))
}

@Test func theReviewerNotTheRoutesGetsAReview() throws {
    let p = try #require(queued(review()))
    var c = reviewConfig()
    c.events.routes = [EventRoute(repo: "acme/*", recipient: "bot:Other")]
    #expect(c.recipient(of: p) == "bot:Checker")
    #expect(c.recipient(of: payload()) == "bot:Other")
    c.events.routes = []
    #expect(c.recipient(of: p) == "bot:Checker" && c.recipient(of: payload()) == nil)
    c.approve.enabled = false
    #expect(c.recipient(of: p) == nil)
    c.approve.enabled = true
    c.approve.reviewer = ""
    #expect(c.recipient(of: p) == nil)
    #expect(!EventKind.routable.contains(.review))
}

@Test func aHeadIsAskedOnceThroughASendATitleAndACIRerun() throws {
    let r = try Record()
    #expect(try r.reviewPass([theirs()]) == ["c0ffee"])
    #expect(try r.reviewPass([theirs()]) == [])
    #expect(try r.store.pendingEvents().count == 1)
    #expect(try r.reviewPass([theirs()], send: true) == [])
    #expect(try r.reviewPass([theirs(title: "ABC-3 Add two exports")]) == [])
    #expect(try r.reviewPass([theirs(rollup: "PENDING")]) == [])
    #expect(try r.reviewPass([theirs()]) == [])
    #expect(try r.store.pendingEvents().isEmpty)
    #expect(try r.reviewPass([theirs(head: "beef")]) == ["beef"])
    #expect(try r.store.pendingEvents().map(\.payload.headSHA) == ["beef"])
    // Another base is another diff.
    #expect(try r.reviewPass([theirs(head: "beef", base: "main")], send: true) == ["beef"])
    #expect(try r.reviewPass([theirs(head: "beef", base: "main")]) == [])
    #expect(try r.store.eventNotices().map(\.payload.base) == ["main"])
}

@Test func aPRThatNoLongerPassesSendsNothingLate() throws {
    let r = try Record()
    #expect(try r.reviewPass([theirs(), theirs(10)]) == ["c0ffee", "c0ffee"])
    #expect(try r.reviewPass([theirs(rollup: "FAILURE")]) == [])
    #expect(try r.store.pendingEvents().isEmpty)
    // Green again before a send: it asks.
    #expect(try r.reviewPass([theirs()]) == ["c0ffee"])
}

@Test func keepReviewsDeletesOnlyUnsentReviewsNotInTheSet() throws {
    let r = try Record()
    var blocked = pr()
    blocked.mergeStateStatus = "DIRTY"
    try r.apply([blocked])
    try r.store.apply(review(theirs(1)), at: t0)
    try r.store.eventSent(try #require(try r.store.pendingEvents().first { $0.number == 1 }), at: t0)
    try r.store.apply(review(theirs(2)), at: t0)
    try r.store.apply(review(theirs(3)), at: t0)
    try r.store.keepReviews(["acme/api#3 review c0ffee dev"], sending: nil)
    #expect(try Set(r.store.eventNotices().map(\.number)) == [7, 1, 3])
    try r.store.keepReviews([], sending: nil)
    #expect(try Set(r.store.eventNotices().map(\.number)) == [7, 1])
}

@Test func aReviewLeavesTheNoticesAndTheRoutesOfOtherPRs() throws {
    let r = try Record()
    var mine = pr(7, repo: "acme/api")
    mine.mergeStateStatus = "DIRTY"
    try r.apply([mine])
    let before = try r.store.eventNotices()
    _ = try r.reviewPass([theirs()])
    try r.store.clearBlockedEvents(open: [mine])
    let all = try r.store.eventNotices()
    #expect(all.filter { $0.payload.kind != .review } == before && all.count == 2)
    let routes = [EventRoute(repo: "acme/*", recipient: "bot:A")]
    #expect(Events.notices(of: 0, routes: routes, all) == before)
    #expect(Events.status(of: all.filter { $0.payload.kind == .review }, orcaWaits: true) == .waiting(count: 1))
}

@Test func aReviewThatFailedGetsNoNewTriesFromAPassThatDidNotWantIt() throws {
    for tries in [2, 5] {
        let r = try Record()
        _ = try r.reviewPass([theirs()])
        try r.fail(times: tries)
        _ = try r.reviewPass([theirs(rollup: "PENDING")])
        #expect(try r.store.pendingEvents().isEmpty)
        // The failure stays in Last Call.
        #expect(try Events.failed(r.store.eventNotices(), dismissed: []).count == (tries == 5 ? 1 : 0))
        #expect(try r.reviewPass([theirs()]) == [])
        #expect(try r.store.eventNotices().map(\.tries) == [tries])
        #expect(try r.store.pendingEvents().count == (tries == 5 ? 0 : 1))
        // Send Again, and a new state, give the tries back.
        try r.store.resetTries(try r.store.eventNotices())
        #expect(try r.store.pendingEvents().map(\.tries) == [0])
        try r.fail(times: 5)
        #expect(try r.reviewPass([theirs(head: "beef")]) == ["beef"])
        #expect(try r.store.pendingEvents().map(\.tries) == [0])
    }
}

@Test func aHeldReviewGoesAfter90Days() throws {
    let r = try Record()
    _ = try r.reviewPass([theirs()])
    try r.fail(times: 1)
    _ = try r.reviewPass([])
    try r.store.prune(now: t0.addingTimeInterval(89 * 86_400))
    #expect(try r.store.eventNotices().map(\.held) == [true])
    try r.store.prune(now: t0.addingTimeInterval(91 * 86_400))
    #expect(try r.store.eventNotices().isEmpty)
}

@Test func aSkipSaysWhatHappenedToTheReview() throws {
    let r = try Record()
    let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [], approveCandidates: [theirs()])
    func reason() throws -> String? {
        guard case .skip(_, _, let why, _) = try r.store.plan(snap, config: reviewConfig()).first else { return nil }
        return why
    }
    #expect(try reason() == nil)
    _ = try r.reviewPass([theirs()])
    #expect(try reason() == "review queued, not sent yet")
    try r.fail(times: 5)
    #expect(try reason() == "review not sent after 5 tries")
    #expect(Chip.reason("review not sent after 5 tries").tone == .failed)
    try r.store.resetTries(try r.store.eventNotices())
    _ = try r.reviewPass([theirs()], send: true)
    #expect(try reason() == "review sent for this commit and base")
}

// MARK: 10. The review request in the notice

@Test func theRequestTimeIsInThePayloadOnlyWithARequest() throws {
    let at = Date(timeIntervalSince1970: 1_798_622_142.9)
    let p = try #require(queued(Events.review(theirs(), reviewer: "bot:Checker", reasons: [], requestedAt: at, config: reviewConfig(), at: t0)))
    let json = String(decoding: try p.json(), as: UTF8.self)
    #expect(json.contains(#""repo":"acme/api","requested_at":"2026-12-30T09:15:42Z","schema_version":1,"#))
    #expect(try JSONDecoder().decode(EventPayload.self, from: p.json()) == p)
    let r = try Record()
    try r.store.apply(.queue(p, state: "review c0ffee dev"), at: t0)
    #expect(try r.store.eventNotices().map(\.payload) == [p])
}

@Test func aStoredStateOfAnOlderVersionStillCountsForItsCommit() throws {
    #expect(ReviewState("review c0ffee dev 2026-12-30T09:15:42Z")?.text == "review c0ffee dev 2026-12-30T09:15:42Z")
    #expect(ReviewState("blocked c0ffee ci_failing") == nil && ReviewState("merged") == nil)
    let r = try Record()
    try r.store.apply(.queue(try #require(queued(review())), state: "review c0ffee dev"), at: t0)
    #expect(try r.reviewPass([theirs()], send: true) == [])
    #expect(try r.reviewPass([theirs()]) == [] && r.reviewPass([theirs(head: "beef")]) == ["beef"])
}
