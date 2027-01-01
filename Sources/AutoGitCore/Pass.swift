import Foundation

/// One pass of both functions over a snapshot: what to approve, what to merge, and what to skip and why.
public enum Pass {
    public enum Action: Equatable, Sendable {
        case approve(ApproveCandidate)
        /// A review notice to the reviewer in place of the approval. `reasons`: `ApproveRules.pathRisks`. `requestedAt`:
        /// the time of the review request that it answers, nil when it goes for the commit.
        case review(ApproveCandidate, reviewer: String, reasons: [String], requestedAt: Date? = nil)
        case merge(PullRequest, arguments: [String])
        /// Only from My PRs (PRS-8); a pass never plans it.
        case close(PullRequest)
        /// `who`: the author of a teammate's PR, or "merge" for the user's own PR.
        case skip(url: URL, who: String, reason: String, title: String)

        /// The log line without the stamp. `done` is false for a dry run.
        public func line(done: Bool) -> String {
            switch self {
            case .approve(let pr): "\(done ? "approved" : "would approve") \(pr.url) (\(pr.author))"
            case .review(let pr, let reviewer, _, _): done ? "queued a review by \(ApproveSettings.name(of: reviewer)) of \(pr.url) (\(pr.author))"
                : "would ask \(ApproveSettings.name(of: reviewer)) to review \(pr.url) (\(pr.author))"
            case .merge(let pr, _): "\(done ? "merged" : "would merge") \(pr.url) (merge)"
            case .close(let pr): "closed \(pr.url) (close)"
            case .skip(let url, let who, let reason, _): "skip \(url) (\(who)): \(reason)"
            }
        }

        /// The `gh` arguments of an action that writes to GitHub; nil for a review and a skip.
        public func arguments(reviewBody: String) -> [String]? {
            switch self {
            case .approve(let pr): Pass.approveArguments(pr, body: reviewBody)
            case .merge(_, let args): args
            case .close(let pr): Pass.closeArguments(pr)
            case .review, .skip: nil
            }
        }
    }

    /// Runs the actions of a live pass in order: the GitHub write of each one that writes, then `record` with the
    /// write's error. A record that fails stops the pass, so no approve or merge runs without its record. Returns the
    /// error that stopped the pass, or nil. Each action is checked again (`current`) just before it starts: the main actor
    /// starts the write with no suspension after that check. `c`: the settings of the plan.
    @MainActor public static func perform(_ plan: [Action], config c: ConfigFields, settings: () -> (ConfigFields, String?),
                                          off: () -> String?, write: @MainActor ([String]) async -> String?,
                                          record: (Action, String?) async -> Bool) async -> String? {
        for planned in plan {
            let action = current(planned, config: c, now: settings(), off: off())
            var error: String?
            if let args = action.arguments(reviewBody: c.approve.reviewBody) { error = await write(args) }
            guard await record(action, error) else { return recordFailed }
        }
        return nil
    }

    /// The error of a pass that stopped after an action: the action is done, and the record does not have it.
    static let recordFailed = "cannot write the record"

    /// Skip reasons from a stop, a rule turned off or the settings: they say nothing about the PR. A test checks them.
    static let interruptions = [
        "House Rules was stopped", "House Rules was turned off", "Auto Review is off", "Auto Merge is off",
        "cannot read current Auto Review settings", "cannot read current Auto Merge settings", "Auto Review settings changed during the pass",
    ]

    /// A reason or an error as the user reads it. The record keeps the words that it had before House Rules got the name
    /// Automation, so old and new lines read the same.
    public static func shown(_ text: String) -> String { text.replacing("House Rules was ", with: "Automation was ") }

    /// The action as it can start now: a skip with the reason when it must not (JOB-8). A pass takes minutes, and the user
    /// can stop it or change the rules in that time. The next pass plans the PR again.
    private static func current(_ action: Action, config c: ConfigFields, now: (config: ConfigFields, error: String?), off: String?) -> Action {
        switch action {
        case .approve(let pr), .review(let pr, _, _, _):
            // Any change, not `ApproveRules`: the search applied Authors and Owners, and only the settings of the plan say
            // whether the bodies and the files were read.
            let why = off ?? (now.error != nil ? "cannot read current Auto Review settings"
                : !now.config.approve.enabled ? "Auto Review is off"
                : now.config.approve != c.approve ? "Auto Review settings changed during the pass" : nil)
            return why.map { .skip(url: pr.url, who: pr.author, reason: $0, title: pr.title) } ?? action
        case .merge(let pr, let planned):
            let blocks = MergeRules.blocks(pr, settings: now.config.merge)
            let why = off ?? (now.error != nil ? "cannot read current Auto Merge settings"
                : !now.config.merge.enabled ? "Auto Merge is off"
                : blocks.isEmpty ? nil : MergeBlock.joined(blocks))
            // The method and Delete branch of now, not of the plan.
            return why.map { .skip(url: pr.url, who: "merge", reason: $0, title: pr.title) }
                ?? .merge(pr, arguments: MergeRules.ghArguments(pr, settings: now.config.merge) ?? planned)
        case .close, .skip: return action
        }
    }

    /// The approve function runs when it is on and has authors, or authors on request with a reviewer (with no author, a
    /// search finds every PR). While no bot is picked (SET-11) only a dry run runs it.
    public static func approveRuns(_ s: ApproveSettings, includeOff: Bool) -> Bool {
        (includeOff || (s.enabled && !s.needsBot)) && (!s.authors.isEmpty || s.readsRequests)
    }

    /// `includeOff` plans a function that is off too, for a dry run that shows what it would do. `asked`: the review
    /// notices in the record by PR (`ActionStore.askedReviews`), so the reviewer is asked one time for each head commit and
    /// base, and one time for each request.
    public static func plan(_ snap: GitHubData.Snapshot, config c: ConfigFields, includeOff: Bool = false,
                            asked: [String: EventNotice] = [:]) -> [Action] {
        var out: [Action] = []
        if approveRuns(c.approve, includeOff: includeOff) {
            for pr in snap.approveCandidates {
                func skip(_ why: String) -> Action { .skip(url: pr.url, who: pr.author, reason: why, title: pr.title) }
                // GitHub refuses an approval of the user's own PR. The record has one notice for each PR, so a review would
                // replace its blocked notice.
                if pr.author.caseInsensitiveCompare(snap.user.login) == .orderedSame {
                    out.append(skip("your own PR"))
                } else if !pr.byAuthors && (c.approve.reviewer.isEmpty || pr.request == nil) {
                    // Only an open request brings this author in, and it asks for a review, never for an approval.
                    out.append(skip("author not in the list"))
                } else if !c.approve.reviewer.isEmpty {
                    switch review(pr, settings: c.approve, asked: asked[EventNotice.pr(repo: pr.repo, number: pr.number)]) {
                    case .skip(let why): out.append(skip(why))
                    case .ask(let requestedAt):
                        out.append(.review(pr, reviewer: c.approve.reviewer,
                                           reasons: ApproveRules.pathRisks(pr, patterns: c.approve.skipPaths), requestedAt: requestedAt))
                    }
                } else {
                    out.append(ApproveRules.decide(pr, settings: c.approve).map(skip) ?? .approve(pr))
                }
            }
        }
        if c.merge.enabled || includeOff {
            for pr in snap.prs {
                let blocks = MergeRules.blocks(pr, settings: c.merge)
                if !blocks.isEmpty {
                    out.append(.skip(url: pr.url, who: "merge", reason: MergeBlock.joined(blocks), title: pr.title))
                } else if let args = MergeRules.ghArguments(pr, settings: c.merge) {
                    out.append(.merge(pr, arguments: args))
                }
            }
        }
        return out
    }

    private enum Review { case skip(String), ask(requestedAt: Date?) }

    /// Whether the reviewer is asked about a teammate's PR (EVT-9): first for the open request, then for the head commit and
    /// base.
    private static func review(_ pr: ApproveCandidate, settings s: ApproveSettings, asked: EventNotice?) -> Review {
        let now = ReviewState(pr), before = asked.flatMap { ReviewState($0.state) }
        let sameDiff = before.map(now.sameDiff) ?? false
        if let request = pr.countedRequest {
            if let stop = ApproveRules.stop(request) {
                if !pr.byAuthors { return .skip(stop) }
            } else {
                let sameRequest = now.requestedAt == before?.requestedAt
                if let why = ApproveRules.blockBeforeCI(pr, settings: s) { return .skip(why) }
                if let ci = ApproveRules.ciBlock(pr, settings: s) {
                    guard sameRequest, let asked, asked.sentAt != nil else { return .skip(ApproveRules.requestWaits + ci) }
                    // Only a new commit of a PR of `authors` still waits for CI.
                    return .skip(sameDiff ? Events.askedReason(asked) : pr.byAuthors ? ci : Events.askedReason(asked, "request"))
                }
                // For a PR of `authors`, a notice with the request only in its state went for a commit after the request was used.
                guard let asked, sameRequest, asked.sentAt != nil || sameDiff || (pr.byAuthors && asked.payload.requestedAt == nil) else {
                    return .ask(requestedAt: request.at)
                }
                if !pr.byAuthors { return .skip(Events.askedReason(asked, "request")) }
            }
            // A PR of `authors` goes on: a new commit gets its review, as without a request.
        }
        if let why = ApproveRules.blockBeforeCI(pr, settings: s) { return .skip(why) }
        // CI can run again after the review was sent, and that review waits for nothing.
        if sameDiff, let asked, asked.sentAt != nil { return .skip(Events.askedReason(asked)) }
        if let why = ApproveRules.ciBlock(pr, settings: s) { return .skip(why) }
        // An unsent notice whose request ended has another state, so `keepReviews` holds it for good: queue it again. Only
        // when it is held, because the send of one that is not can be in progress.
        if sameDiff, let asked, asked.failed || !asked.held || before == now {
            return .skip(Events.askedReason(asked))
        }
        return .ask(requestedAt: nil)
    }

    /// The `gh` arguments that close one of the user's PRs. The branch stays, so the PR can open again.
    public static func closeArguments(_ pr: PullRequest) -> [String] {
        ["pr", "close", String(pr.number), "-R", pr.repo]
    }

    /// The `gh` arguments that approve a PR at the head commit that the rules checked, so a commit pushed after the
    /// check does not get the approval (GH-6). `gh pr review` cannot name a commit; the REST call can.
    public static func approveArguments(_ pr: ApproveCandidate, body: String) -> [String] {
        ["api", "--method", "POST", "repos/\(pr.repo)/pulls/\(pr.number)/reviews", "-f", "event=APPROVE", "-f", "commit_id=\(pr.headOid)"]
            + (body.isEmpty ? [] : ["-f", "body=\(body)"])
    }

    /// When the next pass is due. Nil `last` means now.
    public static func nextDue(last: Date?, intervalMinutes: Int) -> Date {
        last.map { $0.addingTimeInterval(TimeInterval(intervalMinutes * 60)) } ?? .distantPast
    }

    /// The ISO UTC stamp at the start of each log line; one stamp for all lines of a pass.
    public static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }
}
