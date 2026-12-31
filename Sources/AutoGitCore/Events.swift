import Foundation

/// What the event command tells: what happened to one of the user's PRs, or a teammate's PR to review.
public enum EventKind: String, Codable, Sendable {
    case merged, blocked, mergeFailed = "merge_failed"
    /// Send Test in Settings only: never in a route's `events` and never in the record.
    case test
    /// A teammate's PR for the reviewer of Auto Review: never in a route's `events`.
    case review

    /// The kinds that a route can send, in the order that Settings shows them.
    public static let routable: [EventKind] = [.merged, .blocked, .mergeFailed]
}

/// The JSON that the event command gets on stdin. Every key is always there; a value that is not known is null.
public struct EventPayload: Codable, Equatable, Sendable {
    public var schemaVersion = Events.schemaVersion
    public var kind: EventKind
    public var recipient: String
    public var repo: String
    public var number: Int
    public var title: String
    public var url: URL
    public var base: String
    public var headBranch: String?
    public var headSHA: String
    /// Merged only; the sender reads it from GitHub when the merge did not give it.
    public var mergeCommitSHA: String?
    /// merge, squash or rebase; nil only for a review.
    public var mergeMethod: String?
    public var author: String?
    public var approvers: [String]
    /// Blocked: the `MergeBlock.text` of the reasons that notify. Review: `ApproveRules.pathRisks`. Else empty.
    public var reasons: [String]
    /// merge_failed only: the text of the failed `gh pr merge`.
    public var error: String?
    /// A Linear key from the head branch, else from the title.
    public var ticket: String?
    /// ISO 8601 UTC.
    public var at: String
    /// Review only: when the author asked for it (ISO 8601 UTC); nil when the review does not come from a request.
    public var requestedAt: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", kind, recipient, repo, number, title, url, base, headBranch = "head_branch",
             headSHA = "head_sha", mergeCommitSHA = "merge_commit_sha", mergeMethod = "merge_method", author, approvers,
             reasons, error, ticket, at, requestedAt = "requested_at"
    }

    /// `encode`, not `encodeIfPresent`: a nil value is a null, so the command finds each key. Only `requested_at`
    /// is absent when nil, so a message with no request is the same as before the key.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(kind, forKey: .kind)
        try c.encode(recipient, forKey: .recipient)
        try c.encode(repo, forKey: .repo)
        try c.encode(number, forKey: .number)
        try c.encode(title, forKey: .title)
        try c.encode(url, forKey: .url)
        try c.encode(base, forKey: .base)
        try c.encode(headBranch, forKey: .headBranch)
        try c.encode(headSHA, forKey: .headSHA)
        try c.encode(mergeCommitSHA, forKey: .mergeCommitSHA)
        try c.encode(mergeMethod, forKey: .mergeMethod)
        try c.encode(author, forKey: .author)
        try c.encode(approvers, forKey: .approvers)
        try c.encode(reasons, forKey: .reasons)
        try c.encode(error, forKey: .error)
        try c.encode(ticket, forKey: .ticket)
        try c.encode(at, forKey: .at)
        try c.encodeIfPresent(requestedAt, forKey: .requestedAt)
    }

    /// The bytes on the command's stdin and in the record.
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// A change to the stored notice of one PR (`ActionStore.apply`).
public enum EventChange: Equatable, Sendable {
    /// `state` names what the notice tells; the same state again sends nothing.
    case queue(EventPayload, state: String)
    case clear(repo: String, number: Int)
}

/// The state of a review notice: `review <head> <base>[ <request time>]`. One review for each diff: a new title or a rerun
/// of CI is the same state, and another base is a new one. The time is there with each request that counts, also when the
/// notice goes for the diff, so the record knows the request and a snapshot alone gives the same state.
struct ReviewState: Equatable {
    let head: String
    let base: String
    let requestedAt: String?

    init(_ pr: ApproveCandidate) {
        (head, base, requestedAt) = (pr.headOid, pr.base, pr.countedRequest?.at.map(Pass.stamp))
    }

    init?(_ text: String) {
        // A Git ref has no space.
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard (3...4).contains(parts.count), parts[0] == "review" else { return nil }
        (head, base, requestedAt) = (parts[1], parts[2], parts.count == 4 ? parts[3] : nil)
    }

    var text: String { (["review", head, base] + (requestedAt.map { [$0] } ?? [])).joined(separator: " ") }

    func sameDiff(as other: ReviewState) -> Bool { head == other.head && base == other.base }
}

/// The event command: House Rules runs it once for each change of state of a PR.
public enum Events {
    public static let schemaVersion = 1
    /// A notice that failed this many times is not sent again.
    public static let maxTries = 5
    public static let timeout: Duration = .seconds(30)

    enum Decision: Equatable, Sendable { case notify([MergeBlock]), wait, clear }

    /// The PRs that a block tells about. `waits`: it keeps the stored state, also beside another block.
    package enum Tells: Sendable { case anyPR, autoMergePR, never, waits }

    /// Which block tells: the one owner, also for the texts of the Workflow page. A pause of staging and a missing label of
    /// the base never tell, so to end the pause or to add the label is not a new state.
    package static func tells(_ b: MergeBlock) -> Tells {
        switch b {
        case .ciFailing, .mergeState("DIRTY"): .anyPR
        case .ciRunning, .mergeState("UNKNOWN"): .waits
        case .draft, .base, .stagingPaused, .notApproved, .missingLabel, .missingBaseLabel: .never
        case .noChecks, .mergeState, .unresolvedThreads, .unknownMethod: .autoMergePR
        }
    }

    /// What an open PR tells. A draft clears. Running CI or a merge state not known yet waits and keeps the stored state,
    /// also next to a reason that notifies, so a rerun of CI is not a new state. Failing CI and a merge conflict notify
    /// for each PR. Each other reason that tells notifies only for a PR for Auto Merge (rule on, approved, merge base,
    /// required label).
    static func decision(_ pr: PullRequest, blocks: [MergeBlock], settings s: MergeSettings) -> Decision {
        if pr.isDraft { return .clear }
        if blocks.contains(where: { tells($0) == .waits }) { return .wait }
        let forAutoMerge = s.enabled && pr.reviewDecision == "APPROVED" && s.bases.contains(pr.base)
            && (s.requireLabel.isEmpty || pr.labels.contains(s.requireLabel))
        let notifying = blocks.filter { tells($0) == .anyPR || (forAutoMerge && tells($0) == .autoMergePR) }
        return notifying.isEmpty ? .clear : .notify(notifying)
    }

    /// A reason in the state: without its count, so 2 unresolved threads and then 1 is the same state.
    static func key(_ b: MergeBlock) -> String {
        switch b {
        case .draft: "draft"
        case .base: "base"
        case .stagingPaused: "staging_paused"
        case .ciFailing: "ci_failing"
        case .ciRunning: "ci_running"
        case .noChecks: "no_checks"
        case .notApproved: "not_approved"
        case .mergeState(let s): "merge_state:\(s)"
        case .unresolvedThreads: "unresolved_threads"
        case .missingLabel: "missing_label"
        case .missingBaseLabel: "missing_base_label"
        case .unknownMethod: "unknown_method"
        }
    }

    /// The notices of one pass: each merge (`error` nil) or failed merge, and what each other PR of `prs`
    /// tells (`decision`), also with Auto Merge off. A PR that no route names gets no notice. With no command, nothing.
    public static func changes(prs: [PullRequest], merges: [(PullRequest, error: String?)], config c: ConfigFields,
                               at: Date) -> [EventChange] {
        guard !c.events.command.isEmpty else { return [] }
        var out: [EventChange] = []
        for (pr, error) in merges {
            guard let p = payload(error == nil ? .merged : .mergeFailed, pr, config: c, reasons: [], error: error, at: at) else { continue }
            out.append(.queue(p, state: error.map { "merge_failed \(pr.headOid) \($0)" } ?? "merged"))
        }
        let merged = Set(merges.map(\.0.url))
        for pr in prs where !merged.contains(pr.url) {
            switch decision(pr, blocks: MergeRules.blocks(pr, settings: c.merge), settings: c.merge) {
            case .notify(let reasons):
                guard let p = payload(.blocked, pr, config: c, reasons: reasons.map(\.text), error: nil, at: at) else { continue }
                out.append(.queue(p, state: "blocked \(pr.headOid) " + reasons.map(key).joined(separator: ",")))
            case .clear: out.append(.clear(repo: pr.repo, number: pr.number))
            case .wait: break
            }
        }
        return out
    }

    /// The payload of one notice; nil when no route names a recipient.
    static func payload(_ kind: EventKind, _ pr: PullRequest, config c: ConfigFields, reasons: [String], error: String?,
                        at: Date) -> EventPayload? {
        guard let recipient = c.events.recipient(repo: pr.repo, base: pr.base, kind: kind) else { return nil }
        return EventPayload(kind: kind, recipient: recipient, repo: pr.repo, number: pr.number, title: pr.title, url: pr.url,
                            base: pr.base, headBranch: pr.headRef.isEmpty ? nil : pr.headRef, headSHA: pr.headOid,
                            mergeCommitSHA: nil, mergeMethod: MergeRules.method(pr, settings: c.merge).lowercased(),
                            author: pr.author.isEmpty ? nil : pr.author, approvers: pr.approvers, reasons: reasons,
                            error: error, ticket: ticket(title: pr.title, branch: pr.headRef, config: c),
                            at: at.formatted(Date.ISO8601FormatStyle()))
    }

    private static func ticket(title: String, branch: String, config c: ConfigFields) -> String? {
        LinearKeys.extract(title: "", branch: branch, body: "", teamKeys: c.linearTeamKeys).first
            ?? LinearKeys.extract(title: title, branch: "", body: "", teamKeys: c.linearTeamKeys).first
    }

    static func reviewID(_ pr: ApproveCandidate) -> String {
        EventNotice.id(repo: pr.repo, number: pr.number, state: ReviewState(pr).text)
    }

    /// Why a pass does not queue a review again: what happened to its notice.
    static func askedReason(_ n: EventNotice, _ what: String = "commit and base") -> String {
        n.sentAt != nil ? "review sent for this \(what)"
            : n.failed ? "review not sent after \(maxTries) tries" : "review queued, not sent yet"
    }

    public static func reviewIDs(_ plan: [Pass.Action]) -> Set<String> {
        Set(plan.compactMap { if case .review(let pr, _, _, _) = $0 { reviewID(pr) } else { nil } })
    }

    /// Queues with no command too: a review stands for an approval, so it waits.
    public static func review(_ pr: ApproveCandidate, reviewer: String, reasons: [String], requestedAt: Date? = nil,
                              config c: ConfigFields, at: Date) -> EventChange {
        .queue(EventPayload(kind: .review, recipient: reviewer, repo: pr.repo, number: pr.number, title: pr.title, url: pr.url,
                            base: pr.base, headBranch: pr.headRef.isEmpty ? nil : pr.headRef, headSHA: pr.headOid,
                            mergeCommitSHA: nil, mergeMethod: nil, author: pr.author, approvers: [], reasons: reasons,
                            error: nil, ticket: ticket(title: pr.title, branch: pr.headRef, config: c),
                            at: at.formatted(Date.ISO8601FormatStyle()), requestedAt: requestedAt.map(Pass.stamp)),
               state: ReviewState(pr).text)
    }

    /// The command with `{recipient}`, `{kind}`, `{repo}` and `{number}` replaced, also inside a longer argument. One
    /// pass, so a value that has a placeholder in it stays as it is.
    static func arguments(_ command: [String], _ p: EventPayload) -> [String] {
        let values = ["recipient": p.recipient, "kind": p.kind.rawValue, "repo": p.repo, "number": String(p.number)]
        return command.map { arg in arg.replacing(/\{(recipient|kind|repo|number)\}/) { m in values[String(m.1)]! } }
            + (p.kind == .review && Orca.isOrca(command) ? ["--chat", "new"] : [])
    }

    /// `env` (the app's environment when nil) with no `ORCA_*` variable. An app that an agent terminal started has
    /// that terminal's Orca session in them, and Orca refuses a send from inside an agent session (`consumer_fenced`).
    public static func environment(_ env: [String: String]?) -> [String: String] {
        (env ?? ProcessInfo.processInfo.environment).filter { !$0.key.hasPrefix("ORCA_") }
    }

    /// Runs the command with no shell, the payload JSON on stdin, in `environment(env)`. Returns nil on exit 0, else the
    /// error text. With `isolation`, the program starts with no suspension after the call.
    public static func send(_ p: EventPayload, command: [String], env: [String: String]?,
                            timeout: Duration = Events.timeout, isolation: isolated (any Actor)? = nil) async -> String? {
        do {
            let r = try await Shell.run(command[0], Array(arguments(command, p).dropFirst()), env: environment(env),
                                        input: try p.json(), timeout: timeout, isolation: isolation)
            return r.status == 0 ? nil : "status \(r.status): \(String(r.message.prefix(300)))"
        } catch {
            return error.localizedDescription
        }
    }

    /// `gh pr view N -R repo --json mergeCommit`: the merge commit of a merged PR.
    public static func mergeCommitArguments(_ p: EventPayload) -> [String] {
        ["pr", "view", String(p.number), "-R", p.repo, "--json", "mergeCommit"]
    }

    /// The commit in the reply to `mergeCommitArguments`; nil when the reply has none.
    public static func mergeCommit(_ json: Data) -> String? {
        struct Reply: Decodable {
            struct Commit: Decodable { let oid: String }
            let mergeCommit: Commit?
        }
        return (try? JSONDecoder().decode(Reply.self, from: json))?.mergeCommit?.oid
    }
}
