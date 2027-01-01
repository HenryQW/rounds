import Foundation

/// What Activity shows, as the record has it (`ActionStore.activity`). `ActivityFeed` makes the page from it.
public struct ActivitySnapshot: Sendable {
    /// What proves that a failure on a PR is over. No value: the record does not prove it.
    public enum Ended: Equatable, Sendable {
        /// A later action on the PR worked.
        case action(ActionRecord.Kind, Date)
        /// The PR is no longer open.
        case left(Date)
        /// A later pass, by its start, looked at the PR with the same rule and had no error.
        case pass(Date)
    }

    public struct Failure: Equatable, Sendable {
        public let record: ActionRecord
        public let ended: Ended?
    }

    public let since: Date
    public let dryRun: Bool
    /// Newest first, from `since` or from the last good pass when that is older.
    public let passes: [PassSummary]
    /// The actions from `since` that are not plain skips, newest first.
    public let actions: [ActionRecord]
    /// Every action of the last good pass.
    public let latest: [ActionRecord]
    /// The failed actions of all time, by PR and oldest first.
    public let failures: [Failure]
    /// `failures` stops at `ActivityFeed.maxOpen`, and the record has more.
    public let moreFailures: Bool
    /// The review notices, sent or not.
    public let reviews: [EventNotice]
}

/// One line in the history of a PR: a result, and the passes in a row that had it.
public struct PRHistoryEntry: Equatable, Sendable {
    /// When the first of the passes had it, and what started that pass.
    public internal(set) var at: Date
    public let status: String
    public internal(set) var trigger: String
    public internal(set) var passes: Int
}

/// Activity by day: what failed and is still open, what waits for CI, what is new, and what each day did.
public enum ActivityFeed {
    /// The most PRs with an open failure that the page reads.
    static let maxOpen = 100

    /// The start of the first of the 7 days that the page shows.
    public static func start(now: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
    }

    /// `visit`: the last look (nil: no new group). `retries`: what the next pass does with the settings of now. A failed
    /// review row has its `EventNotice.id`, for Send Again.
    public static func sections(_ s: ActivitySnapshot, now: Date, calendar: Calendar, visit: Date?,
                                retries: Set<ActionRecord.Kind> = [.merge, .approve]) -> [PRSection] {
        let words = Words(now: now, calendar: calendar)
        let asked = Asked(s.actions, s.reviews), notSent = s.reviews.filter(\.failed)
        // A review with no try left is in Failed, and not also queued.
        let isNotSent = { (a: ActionRecord) in a.kind == .review && notSent.contains { $0.repo == a.repo && $0.number == a.number && $0.payload.headSHA == a.headSHA } }
        var events = s.actions.filter { $0.ok && $0.kind != .error && !isNotSent($0) }.map { Event(at: $0.at, row: row($0, dryRun: s.dryRun, asked: asked)) }
        var open: [Event] = []
        for (event, isOpen) in passFailures(s, words) + actionFailures(s, words, retries: retries) {
            if isOpen { open.append(event) } else if event.at >= s.since { events.append(event) }
        }
        open.sort { $0.at > $1.at }
        events.sort { $0.at > $1.at }

        // A failed review comes first: only the user can send it again.
        let reviews = notSent.sorted { $0.at > $1.at }.map { Event(at: $0.at, row: row($0)) }
        let failed = (reviews + open).map { event in
            var row = event.row
            row.mark = .openError
            row.time = words.time(event.at)
            return row
        }
        var sections = failed.isEmpty ? [] : [PRSection(id: "failed", title: "Failed",
                                                             // The page does not know how many more there are, so it gives no count.
                                                             count: s.moreFailures ? nil : failed.count, note: s.moreFailures ? "The newest \(maxOpen). There are more." : nil, rows: failed)]
        if let pass = s.passes.first(where: \.isGood) {
            sections.append(waiting(s, pass: pass, failed: Set(failed.compactMap(\.url)), words))
        }

        let new = visit.map { v in events.filter { $0.at > v } } ?? []
        if let visit, !new.isEmpty {
            sections.append(PRSection(id: "new", title: "New since you looked \(words.when(visit))", rows: new.map { event in
                var row = event.row
                row.time = words.time(event.at)
                return row
            }))
        }
        let rest = Dictionary(grouping: events.dropFirst(new.count)) { calendar.startOfDay(for: $0.at) }
        let passes = Dictionary(grouping: s.passes.filter { $0.started >= s.since }) { calendar.startOfDay(for: $0.started) }
        for day in Set(rest.keys).union(passes.keys).sorted(by: >) {
            let earlier = calendar.isDate(day, inSameDayAs: now) && new.contains { calendar.isDate($0.at, inSameDayAs: now) }
            sections.append(PRSection(id: "day \(Int(day.timeIntervalSince1970))", title: earlier ? "Earlier today" : words.day(day),
                                      rows: rest[day]?.map(\.row) ?? [],
                                      folds: passes[day].map { [passLine($0, day: day, suffix: earlier ? " today" : "", dryRun: s.dryRun, words)] } ?? []))
        }
        return sections
    }

    /// The rows of a pass that the user opens (`PRSection.Fold.passID`): every action, the skips with their reasons.
    public static func rows(_ actions: [ActionRecord], dryRun: Bool, reviews: [EventNotice]) -> [PRRow] {
        let asked = Asked(actions, reviews)
        return actions.enumerated().map { i, a in
            var r = a.kind == .skip && a.ok ? skipRow(a) : a.ok && a.kind != .error ? row(a, dryRun: dryRun, asked: asked) : failedRow(a)
            // The same action is a row of its day.
            r.id = "pass \(a.passID) \(i)"
            return r
        }
    }

    // MARK: Search

    /// The rows of `ActionStore.skips(matching:since:dryRun:)`, each with when the pass skipped the PR.
    public static func earlier(_ skips: [ActionRecord], now: Date, calendar: Calendar) -> [PRRow] {
        let words = Words(now: now, calendar: calendar)
        return skips.map { a in
            var row = skipRow(a)
            row.id = "earlier \(a.url?.absoluteString ?? "")"
            row.time = words.time(a.at)
            return row
        }
    }

    /// The page while a search runs. The other PRs get a section of their own, because they do not wait for CI.
    public static func search(_ sections: [PRSection], _ query: String, earlier: [PRRow], dryRun: Bool) -> [PRSection] {
        var found: [PRSection] = []
        for var section in PRSection.search(sections, query) {
            let others = section.folds.firstIndex { $0.id == "others" }.map { section.folds.remove(at: $0) }
            if !section.rows.isEmpty || !section.folds.isEmpty || others == nil { found.append(section) }
            if let others { found.append(PRSection(id: "others", title: "Skipped in the last pass", note: section.note, rows: others.allRows)) }
        }
        let shown = Set(found.flatMap { $0.rows + $0.folds.flatMap(\.allRows) }.compactMap(\.url))
        let rest = PRSection(id: "earlier", title: dryRun ? "Skipped in dry runs" : "Skipped in earlier passes",
                             rows: earlier.filter { !($0.url.map(shown.contains) ?? false) })
        // An answer for the text before the last key can still be here.
        return found + PRSection.search([rest], query)
    }

    // MARK: Rows

    private struct Event {
        let at: Date
        var row: PRRow
    }

    /// What came of each review that a pass asked for, from its stamp and the one notice that the record keeps for a PR.
    struct Asked {
        /// `replaced`: the PR has a newer notice, so the record cannot tell if a review from before the stamp was sent.
        enum State { case sent, queued, notSent, replaced }

        private var stamped: Set<String> = [], notices: [String: EventNotice] = [:]

        init(_ actions: [ActionRecord], _ reviews: [EventNotice]) {
            for a in actions where a.kind == .review && a.info?.sentAt != nil { stamped.insert(Self.key(a)) }
            for n in reviews { notices[EventNotice.pr(repo: n.repo, number: n.number)] = n }
        }

        func state(_ a: ActionRecord) -> State {
            if a.info?.sentAt != nil { return .sent }
            // A pass deletes only a notice that was not sent (`keepReviews`).
            guard let n = notices[EventNotice.pr(repo: a.repo ?? "", number: a.number ?? 0)] else { return .notSent }
            guard n.payload.headSHA == a.headSHA else { return .replaced }
            if n.sentAt != nil { return stamped.contains(Self.key(a)) ? .replaced : .sent }
            return n.pending ? .queued : .notSent
        }

        private static func key(_ a: ActionRecord) -> String { "\(a.repo ?? "")#\(a.number ?? 0) \(a.headSHA ?? "")" }
    }

    /// The mark and the words of an action that worked.
    private static func outcome(_ a: ActionRecord, dryRun: Bool, asked: Asked) -> (RowMark, Chip) {
        let bot = bot(a.info?.reviewer ?? "")
        return switch a.kind {
        case .approve: dryRun ? (.wouldApprove, Chip("Would approve", tone: .ready)) : (.approved, Chip("Approved", tone: .ready))
        case .merge: dryRun ? (.wouldMerge, Chip("Would merge", tone: .ready)) : (.merged, Chip("Merged", tone: .merged))
        case .close: (.closed, Chip("Closed", tone: .muted))
        case .review where dryRun: (.wouldAsk, Chip("Would ask \(bot) to review", tone: .ready))
        case .review: switch asked.state(a) {
            case .sent: (.sent, Chip("Sent to \(bot) for review", tone: .ready))
            case .queued: (.queued, Chip("Queued for \(bot)", tone: .ready))
            case .notSent: (.notSent, Chip("Not sent to \(bot)", tone: .muted))
            case .replaced: (.notSent, Chip("Replaced by a newer review", tone: .muted))
            }
        case .skip, .error: (.skipped, Chip("Skipped", tone: .muted))
        }
    }

    private static func row(_ a: ActionRecord, dryRun: Bool, asked: Asked) -> PRRow {
        let (mark, status) = outcome(a, dryRun: dryRun, asked: asked)
        var row = base(a, mark: mark, status: status)
        row.notes = a.info == nil ? [a.text] : risks(a.reason ?? "")
        return row
    }

    private static func failedRow(_ a: ActionRecord) -> PRRow {
        var row = base(a, mark: .error, status: Chip(failedText(a.kind), tone: .failed))
        row.notes = [a.text]
        return row
    }

    private static func skipRow(_ a: ActionRecord) -> PRRow {
        var row = base(a, mark: .skipped, status: nil)
        row.time = nil
        if let reason = a.reason { row.reasons = Chip.reasons(reason) } else { row.notes = [a.text] }
        return row
    }

    /// A row from before passes stored the PR facts has the PR as its title.
    private static func base(_ a: ActionRecord, mark: RowMark, status: Chip?) -> PRRow {
        let ref = a.repo.flatMap { repo in a.number.map { "\(repo) #\($0)" } }, info = a.info
        var row = PRRow(id: "\(a.passID) \(a.kind.rawValue) \(ref ?? "")", mark: mark, title: info?.title ?? ref ?? "Pass error",
                        subtitle: info == nil ? "" : [ref, info?.author].compactMap { $0 }.joined(separator: " · "), time: .clock(a.at), url: a.url)
        row.status = status
        return row
    }

    private static func row(_ n: EventNotice) -> PRRow {
        var row = PRRow(id: n.id, mark: .openError, title: n.payload.title,
                        subtitle: ["\(n.repo) #\(n.number)", n.payload.author].compactMap { $0 }.joined(separator: " · "), url: n.payload.url)
        row.status = Chip("Review not sent to \(bot(n.payload.recipient)) after \(n.tries) tries", tone: .failed)
        row.notes = [n.error, n.held ? "The last pass did not want this review. Send Again waits for a pass that does." : nil].compactMap { $0 }
        return row
    }

    private static func failedText(_ kind: ActionRecord.Kind) -> String {
        switch kind {
        case .approve: "Approval failed"
        case .merge: "Merge failed"
        case .close: "Close failed"
        case .review, .skip, .error: "Failed"
        }
    }

    /// "bot:Checker" is the address of the bot Checker.
    private static func bot(_ reviewer: String) -> String {
        let name = ApproveSettings.name(of: reviewer)
        return name.hasPrefix("bot:") ? String(name.dropFirst(4)) : name
    }

    /// `ApproveRules.pathRisks` for a reader: the paths in one line, then each other reason.
    private static func risks(_ reason: String) -> [String] {
        let all = reason.components(separatedBy: Chip.separator).filter { !$0.isEmpty }
        let paths = all.filter { $0.hasPrefix("changes ") }.map { String($0.dropFirst(8)) }
        return (paths.isEmpty ? [] : ["Risk path\(paths.count == 1 ? "" : "s"): \(paths.joined(separator: ", "))"])
            + all.filter { !$0.hasPrefix("changes ") }.map(PRList.sentence)
    }

    /// What one pass did with a PR. Nil for the skip of the user's own PR by Auto Review: the skip of Auto Merge says why.
    static func historyText(_ a: ActionRecord, asked: Asked) -> String? {
        guard a.ok, a.kind != .error else { return "\(failedText(a.kind)): \(a.text)" }
        guard a.kind == .skip else { return outcome(a, dryRun: false, asked: asked).1.text }
        guard let info = a.info, let reason = a.reason else { return a.text }
        if reason == ownPR { return nil }
        let text = reason.replacing(Chip.separator, with: ", ")
        // "Not reviewed: review sent" would say two things.
        return reason.hasPrefix("review ") ? PRList.sentence(text) : "\(info.author == nil ? "Not merged" : "Not reviewed"): \(text)"
    }

    // MARK: Failures

    /// The errors that stopped a pass. The same error in failed passes in a row is one row, at the last of them.
    private static func passFailures(_ s: ActivitySnapshot, _ words: Words) -> [(Event, isOpen: Bool)] {
        var runs: [(passes: [PassSummary], ended: PassSummary?)] = [], later: PassSummary?
        for pass in s.passes {
            if pass.isGood { later = pass }
            guard pass.error != nil else { continue }
            if let last = runs.last, last.ended?.id == later?.id, GitHubState.isSameError(last.passes[0].error, pass.error) {
                runs[runs.count - 1].passes.append(pass)
            } else {
                runs.append(([pass], later))
            }
        }
        return runs.map { passes, ended in
            let last = passes[0]
            var row = PRRow(id: "\(last.id) pass error", mark: .error,
                            title: last.error == Pass.recordFailed || last.counts.values.reduce(0, +) > 1 ? "Pass stopped" : "Pass failed before any action",
                            subtitle: s.dryRun ? "" : PRList.triggerName(last), time: .clock(last.started))
            row.status = Chip(last.error ?? "", tone: .failed)
            row.notes = [since(passes.count, passes[passes.count - 1].started, words), ended.map { "Worked again \(words.when($0.started))" }].compactMap { $0 }
            return (Event(at: last.started, row: row), !s.dryRun && ended == nil)
        }
    }

    /// The failed actions. Failures of one PR with no proof between them are one row, at the last of them.
    private static func actionFailures(_ s: ActivitySnapshot, _ words: Words, retries: Set<ActionRecord.Kind>) -> [(Event, isOpen: Bool)] {
        var out: [(Event, isOpen: Bool)] = [], first: Date?, count = 0
        // A later pass that did not try it, or a merge that the user asked for, says nothing about the next pass.
        let last = s.passes.first(where: \.isGood)?.id
        for (i, f) in s.failures.enumerated() {
            let a = f.record
            first = first ?? a.at
            count += 1
            if f.ended == nil, i + 1 < s.failures.count, s.failures[i + 1].record.isSamePR(a) { continue }
            let ended: String? = switch f.ended {
            case .action(a.kind, let at): "Worked again \(words.when(at))"
            case .action(.approve, let at): "Approved \(words.when(at))"
            case .action(.merge, let at): "Merged \(words.when(at))"
            case .action(.close, let at): "Closed \(words.when(at))"
            case .action(_, let at): "Picked for review \(words.when(at))"
            case .left(let at): "No longer open since \(words.moment(at))"
            case .pass(let at): "No error in the pass \(words.when(at))"
            case nil: nil
            }
            var row = failedRow(a)
            let passes = since(count, first ?? a.at, words)
            if f.ended == nil, !s.dryRun, a.passID == last, retries.contains(a.kind) {
                row.notes.append([passes, "A later pass tries again if the rules allow it."].compactMap { $0 }.joined(separator: ". "))
            } else {
                row.notes += [passes, ended].compactMap { $0 }
            }
            out.append((Event(at: a.at, row: row), f.ended == nil))
            (first, count) = (nil, 0)
        }
        return out
    }

    private static func since(_ count: Int, _ first: Date, _ words: Words) -> String? {
        count == 1 ? nil : "\(count) passes since \(words.moment(first))"
    }

    // MARK: Waiting and other PRs

    static let ownPR = "your own PR"
    private static let ci = [MergeBlock.ciFailing, .ciRunning, .noChecks].map(\.text)

    /// The skips of the last good pass: teammates' PRs that wait only for CI as rows, the others behind one line.
    private static func waiting(_ s: ActivitySnapshot, pass: PassSummary, failed: Set<URL>, _ words: Words) -> PRSection {
        let skips = s.latest.filter { a in a.kind == .skip && a.ok && !(a.url.map(failed.contains) ?? false) }
        var rows: [PRRow] = [], others: [ActionRecord] = []
        for a in skips {
            let reason = a.reason ?? "", asked = reason.hasPrefix(ApproveRules.requestWaits)
            let block = asked ? String(reason.dropFirst(ApproveRules.requestWaits.count)) : reason
            guard ci.contains(block), a.info?.author != nil else {
                others.append(a)
                continue
            }
            let state = Chip.reason(block)
            var row = base(a, mark: .status(state), status: state)
            row.id = "waits \(a.url?.absoluteString ?? "")"
            row.time = nil
            row.reasons = asked ? [Chip("Review requested", tone: .muted)] : []
            rows.append(row)
        }
        // Auto Review and Auto Merge can both skip a PR of the user. The skip of Auto Merge says why.
        let mine = Set(others.filter { $0.reason != ownPR }.compactMap(\.url))
        others.removeAll { a in a.reason == ownPR && (a.url.map(mine.contains) ?? false) }

        let isOld = s.passes.prefix { $0.id != pass.id }.contains { $0.error != nil } || words.now.timeIntervalSince(pass.started) > 3600
        return PRSection(id: "waiting", title: rows.isEmpty ? "No reviews waiting for CI" : "Reviews waiting for CI to pass",
                         count: rows.isEmpty ? nil : rows.count, note: isOld ? "As of \(words.moment(pass.started))" : nil, rows: rows,
                         folds: others.isEmpty ? [] : [otherLine(others, areRest: !rows.isEmpty || !failed.isEmpty)])
    }

    private static func otherLine(_ skips: [ActionRecord], areRest: Bool) -> PRSection.Fold {
        let groups = Dictionary(grouping: skips) { Category(first(of: $0)) }.sorted { a, b in
            let (x, y) = (urgency(a.value), urgency(b.value))
            return (x, b.value.count, a.key.title) < (y, a.value.count, b.key.title)
        }
        var line = PRSection.Fold(id: "others", label: "\(skips.count) \(areRest ? "other " : "")PR\(skips.count == 1 ? "" : "s") skipped", rows: [])
        line.counts = groups.map { .init(number: $0.value.count, label: $0.value.count == 1 ? $0.key.one : $0.key.many) }
        line.folds = groups.map { .init(id: "others \($0.key.title)", label: $0.key.title, rows: $0.value.map { a in
            // Not the pass: a new pass keeps the selection.
            var row = skipRow(a)
            row.id = "other \(a.url?.absoluteString ?? "")"
            return row
        }) }
        return line
    }

    /// The reason to act on first; a row from before passes stored the PR facts has only its log line.
    private static func first(of a: ActionRecord) -> String {
        guard let reason = a.reason else { return "no reason in the record" }
        return reason.components(separatedBy: Chip.separator)[0]
    }

    private static func urgency(_ skips: [ActionRecord]) -> Int {
        skips.map { Chip.urgency(first(of: $0)) }.min() ?? 3
    }

    /// The reasons that count as one, as the title of the group and as words after a number.
    struct Category: Hashable {
        let title: String, one: String, many: String

        private init(title: String, _ one: String, _ many: String? = nil) {
            (self.title, self.one, self.many) = (title, one, many ?? one)
        }

        /// The texts of `MergeBlock.text`, `ApproveRules` and `Events.askedReason`.
        init(_ reason: String) {
            switch reason {
            case "draft": self.init(title: "Drafts", "draft", "drafts")
            case "CI failing": self.init(title: "CI failing", "with failing CI")
            case "CI running": self.init(title: "CI running", "with running CI")
            case "no checks": self.init(title: "No checks", "without checks")
            case "merge conflicts": self.init(title: "Merge conflicts", "with merge conflicts")
            case "behind base": self.init(title: "Behind base", "behind the base")
            case "changes requested": self.init(title: "Changes requested", "has changes requested", "have changes requested")
            case "needs approval": self.init(title: "Needs approval", "needs approval", "need approval")
            case "has enough approvals": self.init(title: "Has enough approvals", "has enough approvals", "have enough approvals")
            case "you approved it already": self.init(title: "Approved by you", "approved by you")
            case "blocked by branch protection": self.init(title: "Blocked by branch protection", "blocked by branch protection")
            case "review queued, not sent yet": self.init(title: "Review queued", "queued for review")
            case _ where reason.hasPrefix("review sent for this "): self.init(title: "Sent for review", "sent for review")
            case _ where reason.hasPrefix("no Auto Merge into "): self.init(title: "Into other bases", "into another base", "into other bases")
            case _ where reason.hasPrefix("base ") && reason.hasSuffix(" excluded"): self.init(title: "Into excluded bases", "into an excluded base", "into excluded bases")
            case _ where reason.contains(" unresolved review thread"): self.init(title: "Unresolved review threads", "with unresolved threads")
            case _ where reason.hasPrefix("label ") && reason.contains(" missing"): self.init(title: "Label missing", "without a label")
            case _ where reason.hasPrefix("title has \"") || reason.hasPrefix("body has \""): self.init(title: "Skip keyword", "with a skip keyword")
            case _ where reason.hasPrefix("changes "): self.init(title: "Risk path", "with a risk path")
            default: self.init(title: PRList.sentence(reason), "with \"\(reason)\"")
            }
        }
    }

    // MARK: Passes

    /// "93 passes today, 87 with nothing to do", with one line a pass in it.
    private static func passLine(_ passes: [PassSummary], day: Date, suffix: String, dryRun: Bool, _ words: Words) -> PRSection.Fold {
        let idle = passes.count(where: isIdle), noun = dryRun ? "dry run" : "pass"
        let label = "\(passes.count) \(passes.count == 1 ? noun : noun + (dryRun ? "s" : "es"))\(suffix)"
        var line = PRSection.Fold(id: "passes \(Int(day.timeIntervalSince1970))",
                                  label: label + (idle == 0 ? "" : idle == passes.count ? ", nothing to do" : ", \(idle) with nothing to do"), rows: [])
        line.folds = passes.map { pass in
            let label = [words.clock(pass.started), dryRun ? nil : PRList.triggerName(pass)].compactMap { $0 }.joined(separator: " · ")
            var fold = PRSection.Fold(id: "pass \(pass.id)", label: label, rows: [])
            fold.note = pass.error ?? (pass.finished == nil ? "Not finished" : isIdle(pass) ? "Nothing to do" : nil)
            fold.counts = pass.countNames.map { .init(number: $0.count, label: $0.name) }
            fold.passID = pass.id
            return fold
        }
        return line
    }

    private static func isIdle(_ pass: PassSummary) -> Bool {
        pass.finished != nil && pass.error == nil && pass.counts.keys.allSatisfy { $0 == .skip }
    }
}

/// The days and times of the page, in the time zone and the language of the calendar.
private struct Words {
    let now: Date
    let calendar: Calendar

    func clock(_ date: Date) -> String { date.formatted(style.hour().minute()) }

    /// "Today", "Yesterday", "Monday" in the last 6 days, else "December 7".
    func day(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: "Today"
        case 1: "Yesterday"
        case 2...6: date.formatted(style.weekday(.wide))
        default: date.formatted(style.month(.wide).day())
        }
    }

    /// "1:10 PM", "yesterday at 1:10 PM", "Monday at 1:10 PM".
    func moment(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: clock(date)
        case 1: "yesterday at \(clock(date))"
        default: "\(day(date)) at \(clock(date))"
        }
    }

    /// The same after a verb: "at 1:10 PM", "yesterday at 1:10 PM", "on Monday at 1:10 PM".
    func when(_ date: Date) -> String {
        switch daysAgo(date) {
        case 0: "at \(moment(date))"
        case 1: moment(date)
        default: "on \(moment(date))"
        }
    }

    /// The time of a row in a group that is not a day: a time of day alone would look like today.
    func time(_ date: Date) -> RowTime { daysAgo(date) == 0 ? .clock(date) : .age(date) }

    private var style: Date.FormatStyle { Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone) }

    private func daysAgo(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    }
}

private extension ActionRecord {
    /// Why a PR was skipped, and the log line or the error, both as the user reads them.
    var reason: String? { info?.reason.map(Pass.shown) }
    var text: String { Pass.shown(detail) }
}
