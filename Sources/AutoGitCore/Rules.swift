import Foundation

public enum CI {
    /// Why CI is not green, or nil when it is: the same words for the approve and merge functions (MRG-3). GitHub's
    /// rollup SUCCESS counts SKIPPED and NEUTRAL checks as green (checked against each check on live PRs, 2026-12-07).
    /// No checks is green only when `allowWithoutChecks` is on.
    public static func block(rollup: String?, allowWithoutChecks: Bool) -> MergeBlock? {
        switch CIState(rollup: rollup) {
        case .passing: nil
        case .none: allowWithoutChecks ? nil : .noChecks
        case .pending: .ciRunning
        case .failing: .ciFailing
        }
    }
}

/// CI state of a PR for display.
public enum CIState: String, Sendable {
    case passing, failing, pending, none

    public init(rollup: String?) {
        switch rollup {
        case nil: self = .none
        case "SUCCESS": self = .passing
        case "PENDING", "EXPECTED": self = .pending
        default: self = .failing
        }
    }
}

/// An open request to the user, by name, to review a teammate's PR: no submitted review of the user is later.
public struct ReviewRequest: Equatable, Sendable {
    /// Nil when the request is not in the PR's last 100 requests.
    var at: Date?
    var reviewedBefore = false
    var approvedByUser = false
    var enoughApprovals = false
    /// The user wrote a change request; one of the reviewer does not count.
    var changesAskedByUser = false
    var reviewInProgress = false
}

/// A teammate's PR that the approve function looks at.
public struct ApproveCandidate: Equatable, Sendable {
    /// The GraphQL node id, for the files query; empty in tests and demo data.
    public let id: String
    public let number: Int
    public let url: URL
    public let repo: String
    public let author: String
    public let isDraft: Bool
    public let base: String
    /// The head commit that the rules check and that the approval names; empty in tests and demo data.
    public let headOid: String
    /// The head branch; empty unless the search ran for a reviewer.
    public let headRef: String
    /// GitHub's check rollup state; nil when the head commit has no checks.
    public let rollupState: String?
    public let title: String
    /// Empty unless the search asked for bodies, which it does only with skip keywords.
    public let body: String
    public let updatedAt: Date?
    /// The changed file paths (first 100) and their count; nil until the files query ran (only with Skip paths).
    public var files: [String]?
    public var changedFiles: Int?
    /// Found by the searches for `ApproveSettings.authors`; false when only the search for review requests found it.
    public var byAuthors: Bool
    public var request: ReviewRequest?

    /// The request when it starts a review by itself. A request before the first review of a PR of `authors` does not:
    /// that review comes anyway.
    var countedRequest: ReviewRequest? { request.flatMap { !byAuthors || $0.reviewedBefore ? $0 : nil } }

    public init(id: String = "", number: Int, url: URL, repo: String, author: String, isDraft: Bool, base: String,
                headOid: String = "", headRef: String = "", rollupState: String?, title: String = "", body: String = "", updatedAt: Date? = nil,
                files: [String]? = nil, changedFiles: Int? = nil, byAuthors: Bool = true, request: ReviewRequest? = nil) {
        self.id = id
        self.files = files
        self.changedFiles = changedFiles
        self.number = number
        self.url = url
        self.repo = repo
        self.author = author
        self.isDraft = isDraft
        self.base = base
        self.headOid = headOid
        self.headRef = headRef
        self.rollupState = rollupState
        self.title = title
        self.body = body
        self.updatedAt = updatedAt
        self.byAuthors = byAuthors
        self.request = request
    }
}

public enum ApproveRules {
    /// nil to approve, or the reason to skip.
    public static func decide(_ pr: ApproveCandidate, settings s: ApproveSettings) -> String? {
        block(pr, settings: s) ?? pathBlock(pr, patterns: s.skipPaths)
    }

    /// Every rule but Skip paths: the reason to skip, also for a PR that goes to the reviewer.
    public static func block(_ pr: ApproveCandidate, settings s: ApproveSettings) -> String? {
        blockBeforeCI(pr, settings: s) ?? ciBlock(pr, settings: s)
    }

    static func ciBlock(_ pr: ApproveCandidate, settings s: ApproveSettings) -> String? {
        s.requireCIGreen ? CI.block(rollup: pr.rollupState, allowWithoutChecks: s.approveWithoutChecks)?.text : nil
    }

    /// The start of the skip reason of a request that waits only for CI.
    static let requestWaits = "review requested" + Chip.separator

    /// Why a request starts no review, or nil.
    static func stop(_ r: ReviewRequest) -> String? {
        if r.approvedByUser { return "you approved it already" }
        if r.enoughApprovals { return "has enough approvals" }
        if r.changesAskedByUser { return "you asked for changes" }
        if r.reviewInProgress { return "you have a review in progress" }
        return r.at == nil ? "request time not known" : nil
    }

    static func blockBeforeCI(_ pr: ApproveCandidate, settings s: ApproveSettings) -> String? {
        if !s.allows(repo: pr.repo) { return "repository not in the list" }
        if s.skipDrafts && pr.isDraft { return "draft" }
        if s.excludeBases.contains(pr.base) { return "base \(pr.base) excluded" }
        // Any case, anywhere in the text: "wip" also finds "[WIP]".
        if let k = s.skipKeywords.first(where: { pr.title.localizedCaseInsensitiveContains($0) }) { return "title has \"\(k)\"" }
        if let k = s.skipKeywords.first(where: { pr.body.localizedCaseInsensitiveContains($0) }) { return "body has \"\(k)\"" }
        return nil
    }

    /// The Skip paths check, last because it needs the files query (D40). A pattern that starts with `!` takes files
    /// out, as in `.gitignore` (`!**/*.Tests/**`). It fails closed: with patterns set, a PR whose files are not known,
    /// or not all listed, is not approved.
    public static func pathBlock(_ pr: ApproveCandidate, patterns: [String]) -> String? {
        pathRisks(pr, patterns: patterns).first
    }

    /// What Skip paths finds in the PR: the reasons of a review notice, which the reviewer gets as hints.
    public static func pathRisks(_ pr: ApproveCandidate, patterns: [String]) -> [String] {
        guard !patterns.isEmpty else { return [] }
        guard let files = pr.files, let count = pr.changedFiles else { return ["changed files not known"] }
        let skip = patterns.filter { !$0.hasPrefix("!") }.map(PathGlob.init)
        let except = patterns.filter { $0.hasPrefix("!") }.map { PathGlob(String($0.dropFirst())) }
        let hits = files.filter { f in skip.contains { $0.matches(f) } && !except.contains { $0.matches(f) } }
        return hits.prefix(20).map { "changes \($0)" }
            + (hits.count > 20 ? ["and \(hits.count - 20) more risk paths"] : [])
            + (count > files.count ? ["more than \(files.count) changed files"] : [])
    }
}

/// The checks of Auto Merge, in the order that its flow chart shows.
public enum MergeCheck: CaseIterable, Sendable {
    case draft, staging, base, ci, approval, mergeState, threads, label, baseLabel, method

    /// One example of each block that this check can give with these settings; empty when the check does not apply.
    public func blocks(for s: MergeSettings) -> [MergeBlock] {
        switch self {
        case .draft: [.draft]
        case .staging: s.isStagingPaused ? [.stagingPaused] : []
        case .base: [.base("")]
        case .ci: [.ciRunning] + (s.allowWithoutChecks ? [] : [.noChecks]) + [.ciFailing]
        case .approval: [.notApproved(nil), .notApproved("CHANGES_REQUESTED")]
        // `MergeRules.blocks` drops BLOCKED and UNSTABLE beside another block, and with no base each PR has the base block.
        case .mergeState:
            (s.bases.isEmpty ? ["UNKNOWN", "DIRTY", "BEHIND"] : ["BLOCKED", "UNKNOWN", "DIRTY", "UNSTABLE", "BEHIND"]).map(MergeBlock.mergeState)
        case .threads: [.unresolvedThreads(1)]
        case .label: s.requireLabel.isEmpty ? [] : [.missingLabel(s.requireLabel)]
        case .baseLabel: s.basesWithOwnLabel.prefix(1).map { .missingBaseLabel(label: $0.label, base: $0.base) }
        case .method: [.unknownMethod("")]
        }
    }
}

/// Why one of the user's own PRs is not merged.
public enum MergeBlock: Equatable, Sendable {
    case draft
    case base(String)
    case stagingPaused
    case ciFailing
    case ciRunning
    case noChecks
    case notApproved(String?)
    case mergeState(String)
    case unresolvedThreads(Int)
    case missingLabel(String)
    case missingBaseLabel(label: String, base: String)
    case unknownMethod(String)

    public var check: MergeCheck {
        switch self {
        case .draft: .draft
        case .base: .base
        case .stagingPaused: .staging
        case .ciFailing, .ciRunning, .noChecks: .ci
        case .notApproved: .approval
        case .mergeState: .mergeState
        case .unresolvedThreads: .threads
        case .missingLabel: .label
        case .missingBaseLabel: .baseLabel
        case .unknownMethod: .method
        }
    }

    /// Several reasons as one text for the log and the record (`ActionInfo.reason`); `Chip.reasons` splits it again.
    public static func joined(_ blocks: [MergeBlock]) -> String {
        blocks.map(\.text).joined(separator: Chip.separator)
    }

    /// The reason in the log, the record and the rows of My PRs, Dry Run and Activity.
    public var text: String {
        switch self {
        case .draft: "draft"
        // The setting is Auto Merge > Base branches; "merge bases" read as a git term (D38).
        case .base(let b): "no Auto Merge into \(b)"
        case .stagingPaused: "staging automatic merges paused"
        case .ciFailing: "CI failing"
        case .ciRunning: "CI running"
        case .noChecks: "no checks"
        case .notApproved(let d): d == "CHANGES_REQUESTED" ? "changes requested" : "needs approval"
        case .mergeState(let s):
            ["BEHIND": "behind base", "DIRTY": "merge conflicts", "BLOCKED": "blocked by branch protection",
             "UNSTABLE": "a check is not green", "UNKNOWN": "merge state not known yet"][s] ?? "merge state \(s)"
        case .unresolvedThreads(let n): "\(n) unresolved review thread\(n == 1 ? "" : "s")"
        case .missingLabel(let l): "label \(l) missing"
        case .missingBaseLabel(let l, let b): "label \(l) missing for \(b)"
        case .unknownMethod(let m): "unknown merge method \(m)"
        }
    }
}

public enum MergeRules {
    /// Every condition that blocks a merge; empty when the PR can merge. A draft is only `[.draft]`. Else the one the
    /// user must act on first comes first (MRG-3): a failure, then the user's move, then work in progress, then
    /// waiting on others (the colours of LST-4); with the same colour, this order: base in the merge bases; CI green;
    /// review decision APPROVED; merge state CLEAN; no unresolved review thread; the required label, when one is set;
    /// the label that the base needs, when one is set and is not the required label; a known merge method. The order
    /// changes only the reasons, never whether the PR merges.
    public static func blocks(_ pr: PullRequest, settings s: MergeSettings) -> [MergeBlock] {
        if pr.isDraft { return [.draft] }
        var all: [MergeBlock] = []
        if !s.bases.contains(pr.base) { all.append(.base(pr.base)) }
        if let block = CI.block(rollup: pr.rollupState, allowWithoutChecks: s.allowWithoutChecks) { all.append(block) }
        if pr.reviewDecision != "APPROVED" { all.append(.notApproved(pr.reviewDecision)) }
        if pr.mergeStateStatus != "CLEAN" { all.append(.mergeState(pr.mergeStateStatus)) }
        if pr.unresolvedThreads > 0 { all.append(.unresolvedThreads(pr.unresolvedThreads)) }
        if !s.requireLabel.isEmpty && !pr.labels.contains(s.requireLabel) { all.append(.missingLabel(s.requireLabel)) }
        if let label = s.label(for: pr.base), label != s.requireLabel,
           !pr.labels.contains(label) { all.append(.missingBaseLabel(label: label, base: pr.base)) }
        if methodFlag(pr, settings: s) == nil { all.append(.unknownMethod(method(pr, settings: s))) }
        // GitHub's BLOCKED and UNSTABLE sum up the review and check rules; next to another reason they say it twice.
        if all.count > 1 { all.removeAll { [.mergeState("BLOCKED"), .mergeState("UNSTABLE")].contains($0) } }
        if pr.base == MergeSettings.stagingBase && s.isStagingPaused { all.insert(.stagingPaused, at: 0) }
        // Sorted by rank, with the list order kept within a rank.
        return all.enumerated().sorted { (urgency($0.element), $0.offset) < (urgency($1.element), $1.offset) }.map(\.element)
    }

    /// Lower acts first: failed, the user's move, running, then everything else.
    static func urgency(_ b: MergeBlock) -> Int {
        switch RowMark.Tone(reason: b.text) {
        case .failed: 0
        case .needsUser: 1
        case .running: 2
        default: 3
        }
    }

    /// The per-repo setting, else the repo's default merge method for the user.
    static func method(_ pr: PullRequest, settings s: MergeSettings) -> String {
        (s.method[pr.repo] ?? pr.defaultMergeMethod).uppercased()
    }

    /// "squash", "a merge commit" or "rebase", for a confirmation.
    public static func methodName(_ pr: PullRequest, settings s: MergeSettings) -> String {
        ["MERGE": "a merge commit", "SQUASH": "squash", "REBASE": "rebase"][method(pr, settings: s)] ?? method(pr, settings: s).lowercased()
    }

    /// The `gh pr merge` flag for the PR's method.
    public static func methodFlag(_ pr: PullRequest, settings s: MergeSettings) -> String? {
        ["MERGE": "--merge", "SQUASH": "--squash", "REBASE": "--rebase"][method(pr, settings: s)]
    }

    /// The `gh` arguments that merge the PR. `--match-head-commit` stops a merge of commits pushed after the check.
    /// Never `--admin`.
    public static func ghArguments(_ pr: PullRequest, settings s: MergeSettings) -> [String]? {
        guard let flag = methodFlag(pr, settings: s) else { return nil }
        return ["pr", "merge", String(pr.number), "-R", pr.repo, flag, "--match-head-commit", pr.headOid]
            + (s.deleteBranch ? ["--delete-branch"] : [])
    }

    /// The `gh` arguments that merge the base into a PR that is behind it (PRS-7): a merge commit, the gh default.
    /// Never `--rebase`, which rewrites the user's branch.
    public static func updateBranchArguments(_ pr: PullRequest) -> [String] {
        ["pr", "update-branch", String(pr.number), "-R", pr.repo]
    }
}
