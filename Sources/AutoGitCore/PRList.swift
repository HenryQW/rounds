import Foundation

/// The state mark at the start of a row: an SF Symbol, its colour role and its VoiceOver name. The shape differs for
/// each state, so colour is never the only cue.
public struct RowMark: Equatable, Sendable {
    /// The Rounds colour roles (DESIGN.md P4, D15): orange needs the user, blue runs, green is ready or done, red is a
    /// failure, grey has nothing to do or waits on others, purple is merged, yellow waits for CI (Activity).
    public enum Tone: Sendable { case running, ready, failed, muted, merged, needsUser, waits }

    public let symbol: String
    public let tone: Tone
    public let name: String
    /// A state that holds now, not a thing that happened: the mark has a filled tile.
    public var filled = false

    public static let ciPassing = RowMark(symbol: "circle.fill", tone: .ready, name: "CI passing")
    public static let ciFailing = RowMark(symbol: "xmark.circle.fill", tone: .failed, name: "CI failing")
    public static let ciRunning = RowMark(symbol: "circle.dotted", tone: .running, name: "CI running")
    public static let ciNone = RowMark(symbol: "circle", tone: .muted, name: "No checks")
    public static let wouldMerge = RowMark(symbol: "arrow.triangle.merge", tone: .ready, name: "Would merge")
    public static let wouldMergeOff = RowMark(symbol: "arrow.triangle.merge", tone: .muted, name: "Would merge, rule off")
    public static let wouldApprove = RowMark(symbol: "checkmark", tone: .ready, name: "Would approve")
    public static let wouldApproveOff = RowMark(symbol: "checkmark", tone: .muted, name: "Would approve, rule off")
    public static let queued = RowMark(symbol: "paperplane", tone: .ready, name: "Queued for review")
    public static let sent = RowMark(symbol: "paperplane.fill", tone: .ready, name: "Sent for review")
    public static let waitsForCI = RowMark(symbol: "hourglass", tone: .waits, name: "Waiting for CI", filled: true)
    public static let wouldAsk = RowMark(symbol: "paperplane", tone: .ready, name: "Would ask to review")
    public static let wouldAskOff = RowMark(symbol: "paperplane", tone: .muted, name: "Would ask to review, rule off")
    public static let merged = RowMark(symbol: "arrow.triangle.merge", tone: .merged, name: "Merged")
    public static let approved = RowMark(symbol: "checkmark", tone: .ready, name: "Approved")
    public static let closed = RowMark(symbol: "xmark", tone: .muted, name: "Closed")
    public static let skipped = RowMark(symbol: "forward", tone: .muted, name: "Skipped")
    public static let error = RowMark(symbol: "exclamationmark.triangle.fill", tone: .failed, name: "Error")
    public static let openError = RowMark(symbol: error.symbol, tone: .failed, name: "Error", filled: true)

    /// The mark of an open PR (D41): the tone and a shape of its first reason, so the row says at a glance what holds
    /// it, in Last Call and in My PRs. With no reason (ready to merge) or as a draft, the CI mark.
    public static func status(_ first: Chip?, ci state: CIState) -> RowMark {
        guard let first else { return ci(state) }
        switch first.tone {
        case .failed where first.text == "CI failing": return ciFailing
        case .failed: return RowMark(symbol: "exclamationmark.triangle.fill", tone: .failed, name: first.text)
        case .needsUser: return RowMark(symbol: "exclamationmark.circle.fill", tone: .needsUser, name: first.text)
        case .running: return RowMark(symbol: "circle.dotted", tone: .running, name: first.text)
        default: return RowMark(symbol: "circle", tone: .muted, name: first.text)
        }
    }

    public static func ci(_ state: CIState) -> RowMark {
        switch state {
        case .passing: ciPassing
        case .failing: ciFailing
        case .pending: ciRunning
        case .none: ciNone
        }
    }
}

extension RowMark.Tone {
    /// The role of a reason text (LST-4): who acts next. Red: a check or the code failed. Orange: the user must act.
    /// Blue: GitHub is still working. Green: done. Grey: nothing to do, or waiting on others, and every reason that it
    /// does not know. Case-insensitive, because rows show the reason in sentence case.
    public init(reason: String) {
        let r = reason.lowercased()
        let words = r.split(separator: " ", maxSplits: 1).map(String.init)
        switch r {
        case "ci failing", "merge conflicts", "a check is not green": self = .failed
        case _ where r.hasPrefix("review not sent after "): self = .failed
        case "changes requested", "behind base": self = .needsUser
        case _ where words.count == 2 && Int(words[0]) != nil
            && ["unresolved review thread", "unresolved review threads"].contains(words[1]): self = .needsUser
        case _ where r.hasPrefix("label ") && (r.hasSuffix(" missing") || r.contains(" missing for ")): self = .needsUser
        case _ where r.hasPrefix("unknown merge method "): self = .needsUser
        case "ci running", "merge state not known yet": self = .running
        default: self = .muted
        }
    }

    /// Lower acts first: failed, the user's move, running, then everything else.
    var urgency: Int {
        switch self {
        case .failed: 0
        case .needsUser: 1
        case .running: 2
        default: 3
        }
    }
}

/// A short status label with its colour role: the reason of a row (LST-4) or a count of a pass (ACT-1).
public struct Chip: Equatable, Sendable {
    public let text: String
    public let tone: RowMark.Tone

    public init(_ text: String, tone: RowMark.Tone) {
        self.text = text
        self.tone = tone
    }

    /// A reason in sentence case with its tone.
    public static func reason(_ text: String) -> Chip {
        Chip(PRList.sentence(text), tone: RowMark.Tone(reason: text))
    }

    /// Between the reasons of one skip in the log and the record ("merge conflicts; needs approval").
    public static let separator = "; "

    /// The chips of a stored reason text: one for each reason, in their order. A record from before D30 has one.
    public static func reasons(_ text: String) -> [Chip] {
        text.components(separatedBy: separator).filter { !$0.isEmpty }.map(reason)
    }
}

/// The time at the end of a row.
public enum RowTime: Equatable, Sendable {
    /// Time since a PR changed, in the format of a session row of Rounds, for example "25 min ago" (D55).
    case age(Date)
    /// The time of day an action ran.
    case clock(Date)
}

/// A Linear issue key that opens its issue.
public struct IssueLink: Equatable, Sendable {
    public let key: String
    public let url: URL
}

/// One row of the shared list (My PRs, Activity). Each page maps its data to it.
public struct PRRow: Identifiable, Equatable, Sendable {
    public internal(set) var id: String
    public var mark: RowMark
    public var title: String
    /// Repo and number, then the author or base. Empty: no subtitle line.
    public var subtitle: String
    /// What happened, in the colour of its tone, before the subtitle ("Merged"); nil on the pages whose mark says it.
    public var status: Chip?
    /// Why the PR waits or was skipped, as chips after the subtitle, the one to act on first first (LST-4, D30).
    public var reasons: [Chip]
    /// Plain lines under the subtitle: the risk paths, the text of an error, when it worked again.
    public var notes: [String] = []
    /// Two subtitle lines, for an error the user must read.
    public var wraps = false
    /// A grey title: a draft.
    public var dimmed = false
    public var time: RowTime?
    /// The approvals mark under the time; nil shows none.
    public var approvals: Int?
    /// The review decision is APPROVED: the approvals mark is green.
    public var approved = false
    public var issues: [IssueLink] = []
    /// The PR; nil for a row with no PR (a pass error).
    public var url: URL?
    /// A row action that runs now ("Merging…"): it shows in place of the reasons and the row buttons (NTF-2).
    public var progress: String?

    public init(id: String, mark: RowMark, title: String, subtitle: String, reasons: [Chip] = [], wraps: Bool = false,
                dimmed: Bool = false, time: RowTime? = nil, approvals: Int? = nil, approved: Bool = false, issues: [IssueLink] = [],
                url: URL? = nil) {
        self.id = id
        self.mark = mark
        self.title = title
        self.subtitle = subtitle
        self.reasons = reasons
        self.wraps = wraps
        self.dimmed = dimmed
        self.time = time
        self.approvals = approvals
        self.approved = approved
        self.issues = issues
        self.url = url
    }

    func matches(_ query: String) -> Bool {
        ([title, subtitle] + [status].compactMap(\.?.text) + reasons.map(\.text) + notes + issues.map(\.key)).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// A section of the shared list: a header that folds, its rows, and rows behind fold lines ("Not merged").
public struct PRSection: Identifiable, Equatable, Sendable {
    /// Rows behind one fold line, closed until the user opens it.
    public struct Fold: Identifiable, Equatable, Sendable {
        /// A part of the content in the line: "34" and "drafts".
        public struct Count: Equatable, Sendable {
            public let number: Int
            public let label: String
        }

        public let id: String
        public var label: String
        public var rows: [PRRow]
        /// Open until the user closes it: the rows that a dry run would act on (D55).
        public var open = false
        /// A link at the end of the line ("Auto Review is off"), and the page that it opens ("auto-approve").
        public var note: String?
        public var noteTarget: String?
        public var counts: [Count] = []
        /// Lines that open in this one, after its rows.
        public var folds: [Fold] = []
        /// The pass whose rows load when the line opens (`ActionStore.actions(passID:)`, `ActivityFeed.rows`).
        public var passID: Int64?

        /// The rows in the line and in every line in it.
        var allRows: [PRRow] { rows + folds.flatMap(\.allRows) }

        /// The fold with only the matching rows; nil when nothing in it matches. A line with nothing in it yet matches by
        /// its own words.
        func search(_ query: String) -> Fold? {
            if rows.isEmpty && folds.isEmpty {
                let line = ([label, note ?? ""] + counts.map { "\($0.number) \($0.label)" }).joined(separator: " ")
                return line.localizedCaseInsensitiveContains(query) ? self : nil
            }
            var f = self
            f.rows = rows.filter { $0.matches(query) }
            f.folds = folds.compactMap { $0.search(query) }
            return f.rows.isEmpty && f.folds.isEmpty ? nil : f
        }
    }

    public let id: String
    public var title: String
    /// The number after the title; nil shows none.
    public var count: Int?
    /// Grey text at the end of the header: "Checking PRs", or a pass's counts. VoiceOver reads it.
    public var note: String?
    /// The note as count chips (ACT-1); empty shows the plain note.
    public var badges: [Chip] = []
    /// The page that the note opens as a link ("auto-approve"); nil: the note is plain text.
    public var noteTarget: String?
    /// Folded until the user unfolds it.
    public var folded = false
    public var rows: [PRRow]
    public var folds: [Fold] = []
    /// Plain grey text under the rows, on what the section is ("Nothing is approved or merged in a dry run.").
    public var footnote: String?

    public init(id: String, title: String, count: Int? = nil, note: String? = nil, badges: [Chip] = [], noteTarget: String? = nil,
                folded: Bool = false, rows: [PRRow], folds: [Fold] = []) {
        self.id = id
        self.title = title
        self.count = count
        self.note = note
        self.badges = badges
        self.noteTarget = noteTarget
        self.folded = folded
        self.rows = rows
        self.folds = folds
    }

    /// The sections with only the rows whose text or issue key contains the query, also in closed folds; sections with no
    /// match go. A section that has only a note before the search stays: the note is its content ("Checking PRs" of a dry
    /// run in progress). An empty query keeps everything.
    public static func search(_ sections: [PRSection], _ query: String) -> [PRSection] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sections }
        return sections.compactMap { section in
            if section.rows.isEmpty && section.folds.isEmpty { return section.note == nil ? nil : section }
            var s = section
            s.rows = s.rows.filter { $0.matches(q) }
            s.folds = s.folds.compactMap { $0.search(q) }
            if s.count != nil { s.count = s.rows.count }
            return s.rows.isEmpty && s.folds.isEmpty ? nil : s
        }
    }
}

/// The mapping from each data source to the sections of the shared list.
public enum PRList {
    /// My PRs by who acts (PRS-1, D32): Needs you (the first reason is red or orange), Ready to merge, Waiting on others
    /// (the first reason is blue or grey), Drafts, from the merge rules. The mark is CI; a waiting row's reasons are every
    /// blocking condition, the one to act on first first (MRG-3). Linear keys show only with a workspace (PRS-4).
    public static func myPRs(_ prs: [PullRequest], config c: ConfigFields) -> [PRSection] {
        var needsYou: [PRRow] = [], ready: [PRRow] = [], waiting: [PRRow] = [], drafts: [PRRow] = []
        for pr in prs {
            let blocks = MergeRules.blocks(pr, settings: c.merge)
            let reasons = blocks == [.draft] ? [] : blocks.map { Chip.reason($0.text) }
            let row = PRRow(id: pr.url.absoluteString, mark: .status(reasons.first, ci: pr.ci), title: pr.title,
                            subtitle: "\(pr.repo) #\(pr.number) · into \(pr.base)", reasons: reasons, dimmed: pr.isDraft, time: .age(pr.updatedAt), approvals: pr.isDraft ? nil : pr.approvals,
                            approved: pr.reviewDecision == "APPROVED", issues: issues(pr.linearKeys, workspace: c.linearWorkspace),
                            url: pr.url)
            switch blocks.first {
            case nil: ready.append(row)
            case .draft?: drafts.append(row)
            default:
                if let tone = row.reasons.first?.tone, tone == .failed || tone == .needsUser { needsYou.append(row) } else { waiting.append(row) }
            }
        }
        return [
            PRSection(id: "needs-you", title: "Needs you", count: needsYou.count, rows: needsYou),
            PRSection(id: "ready", title: "Ready to merge", count: ready.count, rows: ready),
            PRSection(id: "waiting", title: "Waiting on others", count: waiting.count, rows: waiting),
            PRSection(id: "drafts", title: "Drafts", count: drafts.count, rows: drafts),
        ].filter { !$0.rows.isEmpty }
    }

    /// The rows of Needs you, for Last Call in the session window of Rounds (ATT-1).
    public static func needsYou(_ prs: [PullRequest], config c: ConfigFields) -> [PRRow] {
        myPRs(prs, config: c).first { $0.id == "needs-you" }?.rows ?? []
    }

    /// The sections of a dry run. A skip says which rule skipped the PR by its section (D45). A rule that is off says so
    /// once in its section's note, as a link to its Settings page, and its marks are grey. `error` stopped the dry run
    /// before any action.
    public static func dryRun(_ plan: [Pass.Action], config c: ConfigFields, error: String?, at: Date) -> [PRSection] {
        var merge: [PRRow] = [], approve: [PRRow] = [], review: [PRRow] = [], notApproved: [PRRow] = [], notMerged: [PRRow] = []
        func teammate(_ pr: ApproveCandidate, _ id: String, _ mark: RowMark, reasons: [String] = []) -> PRRow {
            let ci = CI.block(rollup: pr.rollupState, allowWithoutChecks: false)?.text ?? "CI green"
            return PRRow(id: "\(id) \(pr.url)", mark: mark, title: pr.title, subtitle: "\(pr.repo) #\(pr.number) · \(pr.author) · \(ci)",
                         reasons: reasons.map(Chip.reason), time: pr.updatedAt.map(RowTime.age), url: pr.url)
        }
        for action in plan {
            switch action {
            case .merge(let pr, let args):
                let method = args.first { ["--merge", "--squash", "--rebase"].contains($0) }.map { String($0.dropFirst(2)) } ?? ""
                let subtitle = "\(pr.repo) #\(pr.number) · into \(pr.base) · \(method)\(c.merge.deleteBranch ? ", delete branch" : "")"
                merge.append(PRRow(id: "merge \(pr.url)", mark: c.merge.enabled ? .wouldMerge : .wouldMergeOff, title: pr.title,
                                   subtitle: subtitle, time: .age(pr.updatedAt), issues: issues(pr.linearKeys, workspace: c.linearWorkspace),
                                   url: pr.url))
            case .approve(let pr):
                approve.append(teammate(pr, "approve", c.approve.enabled ? .wouldApprove : .wouldApproveOff))
            case .review(let pr, _, let reasons, _):
                review.append(teammate(pr, "review", c.approve.enabled ? .wouldAsk : .wouldAskOff, reasons: reasons))
            // A pass never plans a close (PRS-8).
            case .close: break
            case .skip(let url, let who, let reason, let title):
                let ref = pullRef(url)
                let parts = ["\(ref.repo ?? "") #\(ref.number.map(String.init) ?? "")", who == "merge" ? nil : who]
                let row = PRRow(id: "skip \(who) \(url)", mark: .skipped, title: title,
                                subtitle: parts.compactMap { $0 }.joined(separator: " · "), reasons: Chip.reasons(reason), url: url)
                if who == "merge" { notMerged.append(row) } else { notApproved.append(row) }
            }
        }
        let errors = error.map { [PRRow(id: "error", mark: .error, title: "Dry run failed", subtitle: $0, wraps: true, time: .clock(at))] } ?? []
        return [
            PRSection(id: "merge", title: "Would merge", count: merge.count, note: c.merge.enabled ? nil : "Auto Merge is off",
                      noteTarget: c.merge.enabled ? nil : "auto-merge", rows: merge),
            PRSection(id: "approve", title: "Would approve", count: approve.count, note: c.approve.enabled ? nil : "Auto Review is off",
                      noteTarget: c.approve.enabled ? nil : "auto-approve", rows: approve),
            PRSection(id: "review", title: "Would ask \(ApproveSettings.name(of: c.approve.reviewer)) to review", count: review.count,
                      note: !c.approve.enabled ? "Auto Review is off" : c.approve.needsBot ? "Auto Review needs a bot" : nil,
                      noteTarget: c.approve.enabled && !c.approve.needsBot ? nil : "auto-approve", rows: review),
            PRSection(id: "not-approved", title: "Not approved", count: notApproved.count, folded: true, rows: notApproved),
            PRSection(id: "not-merged", title: "Not merged", count: notMerged.count, folded: true, rows: notMerged),
            PRSection(id: "errors", title: "Errors", count: errors.count, rows: errors),
        ].filter { !$0.rows.isEmpty }
    }

    /// Activity: a dry run as one section, above the passes (D55). The sections of `dryRun` are its fold lines, each
    /// with its count ("2 would approve"); what a pass would act on starts open, and a rule that is off keeps
    /// its link. An error is a row. `id` is the dry run's pass, so a new dry run shows unfolded. `finished` is when it
    /// ended ("Today at 3:24 PM"); nil while it runs.
    public static func dryRunSection(_ sections: [PRSection], id: Int64, finished: String?) -> PRSection {
        let errors = sections.first { $0.id == "errors" }?.rows ?? []
        let folds = sections.filter { $0.id != "errors" }.map {
            PRSection.Fold(id: "dry-run \(id) \($0.id)", label: "\($0.rows.count) \($0.title.prefix(1).lowercased() + $0.title.dropFirst())", rows: $0.rows,
                           open: !$0.folded, note: $0.note, noteTarget: $0.noteTarget)
        }
        let note = finished == nil ? "Checking PRs" : errors.isEmpty && folds.isEmpty ? "Nothing to do" : nil
        var section = PRSection(id: "dry-run \(id)", title: finished.map { "Dry run · \($0)" } ?? "Dry run", note: note,
                                rows: errors, folds: folds)
        section.footnote = "Nothing is approved or merged in a dry run. Rules that are off run too."
        return section
    }

    /// Activity: one section for a pass, titled with `when` and its trigger, with its counts as the note and as count
    /// chips (ACT-1). Skips go behind a fold line for each rule, "Not approved" and "Not merged"; with both, each
    /// line has its count, and with one the header's "N skipped" already says it. A pass with nothing but skips is folded. A pass error is one red row. Rows written before
    /// passes stored the PR facts show "repo #number" as the title and the record line as the subtitle. A row shows its
    /// time only when its minute is not the pass's minute, which the header already shows. `showsRequests`: the review
    /// requests that wait for CI are rows, so the section is open.
    public static func activity(_ pass: PassSummary, actions: [ActionRecord], when: String, showsRequests: Bool = false) -> PRSection {
        var rows: [PRRow] = [], notApproved: [PRRow] = [], notMerged: [PRRow] = [], waits = false
        if let error = pass.error {
            rows.append(PRRow(id: "\(pass.id) error", mark: .error, title: "Pass failed before any action", subtitle: error,
                              wraps: true))
        }
        for (i, a) in actions.enumerated() {
            let failed = !a.ok || a.kind == .error
            let ref = a.repo.flatMap { repo in a.number.map { "\(repo) #\($0)" } }
            var row = PRRow(id: "\(pass.id) \(i)", mark: mark(a, failed: failed, dryRun: pass.dryRun), title: ref ?? "Pass error",
                            subtitle: a.detail, wraps: failed,
                            time: Calendar.current.isDate(a.at, equalTo: pass.started, toGranularity: .minute) ? nil : .clock(a.at),
                            url: a.url)
            if let info = a.info {
                row.title = info.title
                row.subtitle = [ref, info.author, info.reviewer.map(ApproveSettings.name(of:)), failed ? a.detail : nil].compactMap { $0 }.joined(separator: " · ")
                if !failed { row.reasons = info.reason.map(Chip.reasons) ?? [] }
            }
            if showsRequests, a.waitingRequest {
                waits = true
                rows.append(row)
            } else if a.kind == .skip && !failed {
                // A skip of the user's own PR has no author; a row from before the facts were stored says "(merge)".
                let own = a.info.map { $0.author == nil } ?? a.detail.contains(" (merge): ")
                if own { notMerged.append(row) } else { notApproved.append(row) }
            } else {
                rows.append(row)
            }
        }
        let both = !notApproved.isEmpty && !notMerged.isEmpty
        let folds = [("approve", "Not approved", notApproved), ("merge", "Not merged", notMerged)].filter { !$0.2.isEmpty }.map {
            PRSection.Fold(id: "pass \(pass.id) \($0.0)", label: both ? "\($0.2.count) \($0.1.lowercased())" : $0.1, rows: $0.2)
        }
        let counts = pass.countsText
        // In the Dry Runs scope every pass is a dry run, so the header does not say it again.
        // The view keeps the user's fold as a change of the default, so a section that opens for a request has its own id.
        return PRSection(id: "pass \(pass.id)" + (waits ? " requests" : ""), title: pass.dryRun ? when : "\(when) · \(triggerName(pass))",
                         note: counts.isEmpty ? (pass.finished == nil ? "Running" : "Nothing to do") : counts,
                         badges: pass.countChips, folded: rows.isEmpty, rows: rows, folds: folds)
    }

    /// Activity: the sections of the passes, newest first. Two or more finished passes in a row that only skipped (no
    /// approve, merge or error row, no pass error) show as one folded section, "<first> to <last>", with one row a pass;
    /// most live passes are such passes. The newest finished live pass shows its waiting review requests, and older ones do
    /// not: they are the same requests again. In a group they are the rows, and the passes go behind a fold line. Every
    /// other pass is one section (`activity(_:actions:when:showsRequests:)`). `when` gives the day and the time
    /// ("Today at 3:24 PM"), `time` the time only.
    public static func activity(passes: [(pass: PassSummary, actions: [ActionRecord])], when: (Date) -> String,
                                time: (Date) -> String) -> [PRSection] {
        func quiet(_ p: (pass: PassSummary, actions: [ActionRecord])) -> Bool {
            p.pass.finished != nil && p.pass.error == nil && p.actions.allSatisfy { $0.kind == .skip && $0.ok }
        }
        var runs: [[(pass: PassSummary, actions: [ActionRecord])]] = []
        for p in passes {
            if quiet(p), let last = runs.last?.last, quiet(last) { runs[runs.count - 1].append(p) } else { runs.append([p]) }
        }
        // A merge or close from My PRs is no pass of the rules, so it does not hide the requests.
        let latest = passes.first { $0.pass.finished != nil && !$0.pass.dryRun && $0.pass.trigger != .manual }?.pass.id
        return runs.map { run -> PRSection in
            guard run.count > 1, let newest = run.first?.pass, let oldest = run.last?.pass else {
                return activity(run[0].pass, actions: run[0].actions, when: when(run[0].pass.started),
                                showsRequests: run[0].pass.id == latest)
            }
            let end = Calendar.current.isDate(oldest.started, inSameDayAs: newest.started) ? time(newest.started) : when(newest.started)
            let rows = run.map { p -> PRRow in
                // In the Dry Runs scope every pass is a dry run, so the row does not say it again.
                PRRow(id: "\(p.pass.id) pass", mark: .skipped,
                      title: p.pass.dryRun ? time(p.pass.started) : "\(time(p.pass.started)) · \(triggerName(p.pass))",
                      subtitle: p.actions.isEmpty ? "Nothing to do" : "\(p.actions.count) skipped")
            }
            let waiting = newest.id == latest ? activity(newest, actions: run[0].actions, when: "", showsRequests: true).rows : []
            if !waiting.isEmpty {
                return PRSection(id: "passes \(oldest.id) requests", title: "\(when(oldest.started)) to \(end)",
                                 note: "\(waiting.count) review request\(waiting.count == 1 ? " waits" : "s wait"), \(run.count) passes", rows: waiting,
                                 folds: [PRSection.Fold(id: "passes \(oldest.id) list", label: "\(run.count) passes", rows: rows)])
            }
            // The oldest pass names the section, so a new pass at the top keeps the user's fold.
            return PRSection(id: "passes \(oldest.id)", title: "\(when(oldest.started)) to \(end)",
                             note: "\(run.count) passes, nothing to do", folded: true, rows: rows)
        }
    }

    /// What started a pass, as the Activity header names it.
    public static func triggerName(_ pass: PassSummary) -> String { triggerName(pass.trigger, pass.source) }

    static func triggerName(_ trigger: PassTrigger?, _ source: PassSource) -> String {
        switch trigger {
        case .schedule: "Schedule"
        case .runNow: "Run Now"
        case .dryRun: "Dry Run"
        case .manual: "My PRs"
        case nil:
            switch source {
            case .app: "App"
            case .cli: "Command line"
            case .backfill: "Log import"
            }
        }
    }

    private static func mark(_ a: ActionRecord, failed: Bool, dryRun: Bool) -> RowMark {
        if failed { return .error }
        return switch a.kind {
        case .approve: dryRun ? .wouldApprove : .approved
        case .review: dryRun ? .wouldAsk : .queued
        case .merge: dryRun ? .wouldMerge : .merged
        case .close: .closed
        case .skip: .skipped
        case .error: .error
        }
    }

    private static func issues(_ keys: [String], workspace: String) -> [IssueLink] {
        keys.compactMap { key in LinearKeys.url(for: key, workspace: workspace).map { IssueLink(key: key, url: $0) } }
    }

    /// A reason as status text: the first letter in capitals ("needs approval" becomes "Needs approval").
    static func sentence(_ s: String) -> String {
        s.prefix(1).uppercased() + s.dropFirst()
    }
}
