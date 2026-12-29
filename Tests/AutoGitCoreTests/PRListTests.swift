import Foundation
import Testing
@testable import AutoGitCore

private let t0 = Date(timeIntervalSince1970: 1796637600)  // 2026-12-07T10:00:00Z

private func pr(_ n: Int, draft: Bool = false, rollup: String? = "SUCCESS", review: String? = "APPROVED") -> PullRequest {
    var p = mergeablePR()
    p.number = n
    p.title = "PR \(n) ABC-\(n)"
    p.url = URL(string: "https://github.com/o/r/pull/\(n)")!
    p.isDraft = draft
    p.rollupState = rollup
    p.reviewDecision = review
    p.linearKeys = ["ABC-\(n)"]
    return p
}

@Test func myPRsGroupByWhoActsWithCIMarksAndEveryBlock() {
    var c = ConfigFields()
    var behind = pr(5, review: "REVIEW_REQUIRED"); behind.mergeStateStatus = "BEHIND"
    let sections = PRList.myPRs([pr(1), pr(2, rollup: "PENDING"), pr(3, review: "CHANGES_REQUESTED"), pr(4, draft: true, rollup: nil),
                                 pr(6, rollup: "FAILURE"), pr(7, review: "REVIEW_REQUIRED"), behind], config: c)
    // A red or orange first reason needs the user; a blue or grey one waits on others (D32).
    #expect(sections.map(\.id) == ["needs-you", "ready", "waiting", "drafts"])
    #expect(sections.map(\.title) == ["Needs you", "Ready to merge", "Waiting on others", "Drafts"])
    #expect(sections.map { $0.rows.map(\.subtitle) } == [["o/r #3 · into dev", "o/r #6 · into dev", "o/r #5 · into dev"],
                                                       ["o/r #1 · into dev"], ["o/r #2 · into dev", "o/r #7 · into dev"],
                                                       ["o/r #4 · into dev"]])
    #expect(sections.map(\.count) == [3, 1, 2, 1])
    #expect(PRList.needsYou([pr(1), pr(2, rollup: "PENDING"), pr(3, review: "CHANGES_REQUESTED"), behind], config: c).map(\.subtitle) == ["o/r #3 · into dev", "o/r #5 · into dev"])
    #expect(PRList.needsYou([pr(1), pr(4, draft: true, rollup: "FAILURE")], config: c).isEmpty)
    let needsYou = sections[0].rows, waiting = sections[2].rows
    #expect(needsYou[0].reasons == [Chip("Changes requested", tone: .needsUser)])
    #expect(needsYou[2].reasons == [Chip("Behind base", tone: .needsUser), Chip("Needs approval", tone: .muted)])
    // The mark is the first reason's tone and shape (D41): a conflict is red, not the green CI dot.
    #expect(needsYou.map(\.mark.tone) == [.needsUser, .failed, .needsUser])
    #expect(needsYou[1].mark == .ciFailing)
    #expect(waiting.map(\.mark.tone) == [.running, .muted] && waiting[1].mark.name == "Needs approval")
    #expect(sections[1].rows[0].mark == .ciPassing)
    var conflict = pr(8); conflict.mergeStateStatus = "DIRTY"
    let red = PRList.myPRs([conflict], config: c)[0].rows[0].mark
    #expect(red.tone == .failed && red.symbol == "exclamationmark.triangle.fill" && red.name == "Merge conflicts")
    #expect(waiting.map(\.reasons) == [[Chip("CI running", tone: .running)], [Chip("Needs approval", tone: .muted)]])
    // The approvals mark is green only when the review decision is APPROVED.
    #expect(waiting.map(\.approved) == [true, false])
    // Ready and draft rows have no reason; a draft is grey and has no approvals mark.
    #expect(sections[1].rows[0].reasons.isEmpty)
    #expect(sections[3].rows[0].reasons.isEmpty)
    #expect(sections[3].rows[0].dimmed && sections[3].rows[0].approvals == nil && sections[3].rows[0].mark == .ciNone)
    // No Linear workspace: no keys (PRS-4).
    #expect(sections[0].rows[0].issues.isEmpty)
    c.linearWorkspace = "acme"
    #expect(PRList.myPRs([pr(1)], config: c)[0].rows[0].issues == [IssueLink(key: "ABC-1", url: URL(string: "https://linear.app/acme/issue/ABC-1")!)])
    #expect(PRList.myPRs([], config: c).isEmpty)
}

@Test func dryRunSaysOnceWhenARuleIsOffAndGreysItsMarks() {
    var c = ConfigFields()
    c.approve.enabled = false
    c.merge.enabled = true
    c.merge.deleteBranch = true
    let candidate = ApproveCandidate(number: 5, url: URL(string: "https://github.com/acme/web/pull/5")!, repo: "acme/web", author: "bob",
                                     isDraft: false, base: "dev", rollupState: nil, title: "Fix typo")
    let plan: [Pass.Action] = [
        .approve(candidate),
        .merge(pr(1), arguments: ["pr", "merge", "1", "-R", "o/r", "--squash", "--match-head-commit", "abc"]),
        .skip(url: URL(string: "https://github.com/o/r/pull/2")!, who: "merge", reason: "needs approval", title: "PR 2"),
        .skip(url: URL(string: "https://github.com/acme/web/pull/6")!, who: "carol", reason: "draft", title: "PR 6"),
    ]
    let sections = PRList.dryRun(plan, config: c, error: nil, at: t0)
    // A skip is under the rule that skipped it (D45).
    #expect(sections.map(\.title) == ["Would merge", "Would approve", "Not approved", "Not merged"])
    #expect(sections.map(\.note) == [nil, "Auto Review is off", nil, nil])
    // The note of a rule that is off opens its Settings page.
    #expect(sections.map(\.noteTarget) == [nil, "auto-approve", nil, nil])
    #expect(sections[0].rows[0].mark == .wouldMerge && sections[0].rows[0].subtitle == "o/r #1 · into dev · squash, delete branch")
    #expect(sections[1].rows[0].mark == .wouldApproveOff && sections[1].rows[0].subtitle == "acme/web #5 · bob · no checks")
    #expect(sections[2].folded && sections[2].rows.map(\.subtitle) == ["acme/web #6 · carol"])
    #expect(sections[3].folded && sections[3].rows.map(\.subtitle) == ["o/r #2"])
    #expect(sections[3].rows[0].reasons == [Chip("Needs approval", tone: .muted)])

    let failed = PRList.dryRun([], config: c, error: "gh: HTTP 502", at: t0)
    #expect(failed.map(\.title) == ["Errors"])
    #expect(failed[0].rows[0].mark == .error && failed[0].rows[0].subtitle == "gh: HTTP 502" && failed[0].rows[0].wraps)

    // Activity shows a dry run as one section (D55): each section is a fold line with its count, and the rows that it
    // would act on are open. A rule that is off keeps its link. An error is a row.
    let one = PRList.dryRunSection(sections, id: 7, finished: "Today at 10:00")
    #expect(one.id == "dry-run 7" && one.title == "Dry run · Today at 10:00" && one.note == nil && one.rows.isEmpty)
    #expect(one.folds.map(\.label) == ["1 would merge", "1 would approve", "1 not approved", "1 not merged"])
    #expect(one.folds.map(\.open) == [true, true, false, false])
    #expect(one.folds.map(\.note) == [nil, "Auto Review is off", nil, nil] && one.folds[1].noteTarget == "auto-approve")
    #expect(one.footnote == "Nothing is approved or merged in a dry run. Rules that are off run too.")
    let running = PRList.dryRunSection([], id: 8, finished: nil)
    #expect(running.title == "Dry run" && running.note == "Checking PRs")
    #expect(PRList.dryRunSection([], id: 8, finished: "x").note == "Nothing to do")
    let stopped = PRList.dryRunSection(failed, id: 9, finished: "x")
    #expect(stopped.rows.map(\.mark) == [.error] && stopped.folds.isEmpty && stopped.note == nil)
}

private func summary(_ id: Int64, dryRun: Bool = false, error: String? = nil, counts: [PassSummary.Kind: Int] = [:]) -> PassSummary {
    PassSummary(id: id, started: t0, finished: t0.addingTimeInterval(2), source: .app, trigger: .schedule, dryRun: dryRun, error: error,
                counts: counts)
}

private func record(_ action: Pass.Action, error: String? = nil) -> ActionRecord {
    action.record(passID: 1, error: error, at: t0, dryRun: false)
}

@Test func activityShowsAPassWithItsSkipsFolded() {
    let skip = Pass.Action.skip(url: URL(string: "https://github.com/acme/web/pull/9")!, who: "bob", reason: "draft", title: "Fix typo")
    let actions = [record(.merge(pr(1), arguments: [])), record(skip), record(.merge(pr(2), arguments: []), error: "status 1: HTTP 405")]
    let s = PRList.activity(summary(1, counts: [.merged: 1, .skip: 1, .error: 1]), actions: actions, when: "Today 10:00")
    #expect(s.title == "Today 10:00 · Schedule" && s.note == "1 merged, 1 skipped, 1 error" && !s.folded)
    #expect(s.badges == [Chip("1 merged", tone: .merged), Chip("1 skipped", tone: .muted), Chip("1 error", tone: .failed)])
    #expect(s.rows.map(\.mark) == [.merged, .error])
    #expect(s.rows.map(\.subtitle) == ["o/r #1", "o/r #2 · status 1: HTTP 405"])
    // One kind of skip: the header's "1 skipped" has the count, so the fold line has none.
    #expect(s.folds.map(\.label) == ["Not approved"] && s.folds[0].rows.map(\.subtitle) == ["acme/web #9 · bob"])
    #expect(s.folds[0].rows.map(\.reasons) == [[Chip("Draft", tone: .muted)]] && s.rows.allSatisfy { $0.reasons.isEmpty })
    // Both kinds: one fold line for each function, with its count.
    let own = Pass.Action.skip(url: URL(string: "https://github.com/o/r/pull/3")!, who: "merge", reason: "needs approval", title: "PR 3")
    let two = PRList.activity(summary(3, counts: [.skip: 3]), actions: [record(own), record(skip), record(own)], when: "x")
    #expect(two.folds.map(\.label) == ["1 not approved", "2 not merged"] && two.folds.map(\.rows.count) == [1, 2])
    #expect(Set(two.folds.map(\.id)).count == 2)
    #expect(s.rows[0].url == URL(string: "https://github.com/o/r/pull/1"))

    // Only skips: the section is folded.
    #expect(PRList.activity(summary(2, counts: [.skip: 1]), actions: [record(skip)], when: "x").folded)
}

@Test func activityShowsARowTimeOnlyWhenItsMinuteIsNotThePassMinute() {
    let merge = Pass.Action.merge(pr(1), arguments: [])
    let actions = [59.0, 61].map { merge.record(passID: 1, error: nil, at: t0.addingTimeInterval($0), dryRun: false) }
    let s = PRList.activity(summary(5, counts: [.merged: 2]), actions: actions, when: "x")
    #expect(s.rows.map(\.time) == [nil, .clock(t0.addingTimeInterval(61))])
}

@Test func activityShowsAPassErrorAndOldRowsWithoutPRFacts() {
    let failed = PRList.activity(summary(3, error: "not signed in", counts: [.error: 1]), actions: [], when: "x")
    #expect(failed.rows.count == 1 && failed.rows[0].mark == .error && failed.rows[0].subtitle == "not signed in" && !failed.folded)
    // The header shows the pass time.
    #expect(failed.rows[0].time == nil)

    var old = record(.approve(ApproveCandidate(number: 7, url: URL(string: "https://github.com/acme/api/pull/7")!, repo: "acme/api",
                                               author: "alice", isDraft: false, base: "dev", rollupState: nil)))
    old.data = nil
    let s = PRList.activity(summary(4, counts: [.approved: 1]), actions: [old], when: "x")
    #expect(s.rows[0].title == "acme/api #7" && s.rows[0].subtitle == "approved https://github.com/acme/api/pull/7 (alice)")
    #expect(s.rows[0].mark == .approved)
}

private func pass(_ id: Int64, minute: Double, running: Bool = false, error: String? = nil) -> PassSummary {
    let at = t0.addingTimeInterval(minute * 60)
    return PassSummary(id: id, started: at, finished: running ? nil : at.addingTimeInterval(2), source: .app, trigger: .schedule,
                       dryRun: false, error: error, counts: [:])
}

@Test func activityGroupsPassesInARowThatOnlySkipped() {
    let skip = record(.skip(url: URL(string: "https://github.com/acme/web/pull/9")!, who: "bob", reason: "draft", title: "Fix typo"))
    let merge = record(.merge(pr(1), arguments: []))
    // Newest first: a merge, three skip-only passes, a pass error, a lone skip-only pass, a running pass.
    let passes: [(pass: PassSummary, actions: [ActionRecord])] = [
        (pass(7, minute: 7), [merge, skip]), (pass(6, minute: 6), [skip, skip]), (pass(5, minute: 5), [skip]),
        (pass(4, minute: 4), []), (pass(3, minute: 3, error: "not signed in"), []), (pass(2, minute: 2), [skip]),
        (pass(1, minute: 1, running: true), [skip]),
    ]
    let sections = PRList.activity(passes: passes, when: { "w\(Int($0.timeIntervalSince(t0) / 60))" },
                                   time: { "t\(Int($0.timeIntervalSince(t0) / 60))" })
    #expect(sections.map(\.id) == ["pass 7", "passes 4", "pass 3", "pass 2", "pass 1"])
    let group = sections[1]
    #expect(group.title == "w4 to t6" && group.note == "3 passes, nothing to do" && group.folded && group.folds.isEmpty)
    // The grouped section keeps its plain grey note.
    #expect(group.badges.isEmpty)
    #expect(group.rows.map(\.title) == ["t6 · Schedule", "t5 · Schedule", "t4 · Schedule"])
    #expect(group.rows.map(\.subtitle) == ["2 skipped", "1 skipped", "Nothing to do"])
    #expect(group.rows.allSatisfy { $0.mark == .skipped && $0.url == nil && $0.time == nil })
    // A lone skip-only pass and a running pass stay normal sections.
    #expect(sections[3].title == "w2 · Schedule" && sections[3].folds.map(\.rows.count) == [1])
    #expect(sections[4].note == "Running" && sections[4].badges.isEmpty)
}

@Test func reasonToneNamesWhoActs() {
    let cases: [(String, RowMark.Tone)] = [
        ("CI failing", .failed), ("merge conflicts", .failed), ("a check is not green", .failed),
        ("changes requested", .needsUser), ("Behind base", .needsUser), ("1 unresolved review thread", .needsUser),
        ("3 unresolved review threads", .needsUser), ("label ready-to-merge missing", .needsUser),
        ("unknown merge method FAST", .needsUser),
        ("CI running", .running), ("Merge state not known yet", .running),
        ("needs approval", .muted), ("draft", .muted), ("no Auto Merge into main", .muted), ("base dev excluded", .muted),
        ("no checks", .muted), ("blocked by branch protection", .muted), ("merge state HAS_HOOKS", .muted),
        ("CI not green yet", .muted), ("many unresolved review threads", .muted), ("", .muted),
    ]
    for (reason, tone) in cases { #expect(RowMark.Tone(reason: reason) == tone, "\(reason)") }
}

@Test func passCountChipsKeepTheOrderOfTheCountsText() {
    let s = summary(1, counts: [.error: 2, .skip: 3, .closed: 1, .wouldMerge: 1, .merged: 1, .wouldApprove: 1, .approved: 2])
    #expect(s.countChips == [
        Chip("2 approved", tone: .ready), Chip("1 would approve", tone: .ready), Chip("1 merged", tone: .merged),
        Chip("1 would merge", tone: .ready), Chip("1 closed", tone: .muted), Chip("3 skipped", tone: .muted),
        Chip("2 errors", tone: .failed),
    ])
    #expect(s.countsText == s.countChips.map(\.text).joined(separator: ", "))
    #expect(summary(2).countChips.isEmpty)
}

@Test func searchKeepsMatchingRowsAndCountsThem() {
    let sections = PRList.myPRs([pr(1), pr(2, rollup: "FAILURE"), pr(3, rollup: "FAILURE")], config: ConfigFields())
    let found = PRSection.search(sections, "pr 3")
    #expect(found.map(\.title) == ["Needs you"] && found[0].count == 1 && found[0].rows[0].title == "PR 3 ABC-3")
    #expect(PRSection.search(sections, "  ") == sections)
    // The reason chip is not in the subtitle, and search still finds it.
    #expect(PRSection.search(sections, "ci failing").first?.rows.count == 2)
    #expect(PRSection.search(sections, "nothing").isEmpty)
    // A dry run in progress has no rows yet: a search keeps its section, so the user sees that it runs.
    let checking = PRList.dryRunSection([], id: 7, finished: nil)
    #expect(PRSection.search([checking] + sections, "pr 3").map(\.id) == [checking.id, found[0].id])
}

@Test func aWaitingRowShowsEveryReasonTheUrgentFirst() {
    var p = pr(5, review: "REVIEW_REQUIRED"); p.mergeStateStatus = "DIRTY"
    let row = PRList.myPRs([p], config: ConfigFields())[0].rows[0]
    #expect(row.reasons == [Chip("Merge conflicts", tone: .failed), Chip("Needs approval", tone: .muted)])
    // Search finds a reason that is not the first.
    #expect(PRSection.search(PRList.myPRs([p], config: ConfigFields()), "needs approval").first?.rows.count == 1)
}

@Test func aSkipKeepsEveryReasonThroughTheRecord() {
    var p = pr(6, rollup: "PENDING"); p.mergeStateStatus = "BEHIND"
    var c = ConfigFields(); c.merge.enabled = true
    let plan = Pass.plan(GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [p], approveCandidates: []), config: c)
    guard case .skip(_, _, let reason, _) = plan.first else { Issue.record("no skip"); return }
    #expect(reason == "behind base; CI running")
    #expect(Chip.reasons(reason) == [Chip("Behind base", tone: .needsUser), Chip("CI running", tone: .running)])
    // A record from before D30 has one reason.
    #expect(Chip.reasons("needs approval") == [Chip("Needs approval", tone: .muted)])
}

// MARK: Status line (D42, D53)

@Test func statusLineColoursTheStateAndShortensTheLastPass() {
    let now = Date(timeIntervalSince1970: 1796700000)
    let due = now.addingTimeInterval(90)
    func summary(_ counts: [PassSummary.Kind: Int], error: String? = nil) -> PassSummary {
        PassSummary(id: 1, started: now.addingTimeInterval(-600), finished: now, source: .app, trigger: .schedule, dryRun: false,
                    error: error, counts: counts)
    }
    let ok = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: nil, last: summary([.skip: 31]))
    #expect(ok.state == "Running" && ok.next == "Next pass in 2 min" && ok.tone == .ready)
    // A pass with only skips shows them; the day is left out for a pass of today.
    #expect(ok.last.hasSuffix(" · 31 skipped") && !ok.last.contains("2026"))
    // The skips give way to what the pass did. In the one line, the time gives way next.
    let did = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: nil,
                         last: summary([.approved: 2, .merged: 1, .skip: 5]))
    #expect(did.last.hasSuffix(" · 2 approved, 1 merged") && did.briefs == [did.last, "2 approved, 1 merged"])
    // An older pass keeps its day, not its counts.
    let later = StatusLine(isOn: false, passRunning: false, due: due, now: now.addingTimeInterval(3 * 86400), problem: nil, recordError: nil,
                           last: summary([.merged: 1]))
    #expect(later.briefs.count == 2 && later.briefs[1].hasPrefix("Last pass ") && later.briefs[0].hasSuffix(" · 1 merged"))
    let stopped = StatusLine(isOn: false, passRunning: false, due: due, now: now, problem: nil, recordError: nil, last: nil)
    #expect(stopped.state == "Stopped" && stopped.next == nil && stopped.briefs == ["No passes yet"] && stopped.tone == .muted)
    // The one line shows the pass in progress in place of the last pass.
    let running = StatusLine(isOn: true, passRunning: true, due: due, now: now, problem: nil, recordError: nil, last: summary([.skip: 1]))
    #expect(running.briefs == ["Pass in progress"] && running.tone == .running)
    // gh, the record and a failed pass are red; the gh warning replaces the state, and the one line has no detail.
    let noGH = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: "Not signed in to GitHub CLI", recordError: nil,
                          last: summary([.skip: 1]))
    #expect(noGH.state == "Not signed in to GitHub CLI" && noGH.next == nil && noGH.briefs.isEmpty && noGH.tone == .failed)
    #expect(StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: nil,
                       last: summary([.error: 1], error: "offline")).tone == .failed)
    #expect(StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: "locked", last: nil).last == "Cannot read the record: locked")
}

@Test func aDryRunSaysThatABotIsNeeded() {
    var c = ConfigFields()
    c.approve.reviewer = ApproveSettings.noBot
    let pr = ApproveCandidate(number: 5, url: URL(string: "https://github.com/acme/web/pull/5")!, repo: "acme/web", author: "bob",
                              isDraft: false, base: "dev", rollupState: "SUCCESS", title: "Fix typo")
    let action = Pass.Action.review(pr, reviewer: ApproveSettings.noBot, reasons: [])
    let dry = PRList.dryRun([action], config: c, error: nil, at: t0)
    #expect(dry.map(\.title) == ["Would ask a bot to review"])
    #expect(dry[0].note == "Auto Review needs a bot" && dry[0].noteTarget == "auto-approve")
    let earlier = PRList.activity(summary(1, dryRun: true, counts: [.wouldAsk: 1]), actions: [record(action)], when: "Today 10:00")
    #expect(earlier.rows[0].subtitle == "acme/web #5 · bob · a bot")
    c.approve.enabled = false
    #expect(PRList.dryRun([action], config: c, error: nil, at: t0)[0].note == "Auto Review is off")
}

@Test func aReviewShowsItsReviewerAndReasons() {
    var c = ConfigFields()
    c.approve.reviewer = "bot:Checker"
    let pr = ApproveCandidate(number: 5, url: URL(string: "https://github.com/acme/web/pull/5")!, repo: "acme/web", author: "bob",
                              isDraft: false, base: "dev", rollupState: "SUCCESS", title: "Fix typo")
    let action = Pass.Action.review(pr, reviewer: "bot:Checker", reasons: ["changes db/1.sql", "more than 100 changed files"])
    let chips = ["Changes db/1.sql", "More than 100 changed files"]

    let dry = PRList.dryRun([action], config: c, error: nil, at: t0)
    #expect(dry.map(\.title) == ["Would ask bot:Checker to review"] && !dry[0].folded && dry[0].note == nil)
    #expect(dry[0].rows[0].mark == .wouldAsk && dry[0].rows[0].subtitle == "acme/web #5 · bob · CI green")
    #expect(dry[0].rows[0].reasons.map(\.text) == chips)
    let fold = PRList.dryRunSection(dry, id: 7, finished: "x").folds[0]
    #expect(fold.label == "1 would ask bot:Checker to review" && fold.open)
    c.approve.enabled = false
    let off = PRList.dryRun([action], config: c, error: nil, at: t0)[0]
    #expect(off.rows[0].mark == .wouldAskOff && off.note == "Auto Review is off" && off.noteTarget == "auto-approve")

    let live = PRList.activity(summary(1, counts: [.queued: 2]), actions: [record(action)], when: "Today 10:00")
    #expect(live.note == "2 queued for review" && live.rows[0].mark == .queued)
    #expect(live.rows[0].subtitle == "acme/web #5 · bob · bot:Checker" && live.rows[0].reasons.map(\.text) == chips)
    #expect(summary(1, dryRun: true, counts: [.wouldAsk: 2]).countsText == "2 would ask to review")
}

@Test func onlyTheNewestFinishedPassShowsItsWaitingRequests() throws {
    func skip(_ n: Int, _ reason: String) -> ActionRecord {
        record(.skip(url: URL(string: "https://github.com/acme/api/pull/\(n)")!, who: "carol", reason: reason, title: "PR \(n)"))
    }
    let asks = skip(12, "review requested; CI running"), draft = skip(13, "draft"), used = skip(14, "review sent for this request")
    func sections(_ passes: [(pass: PassSummary, actions: [ActionRecord])]) -> [PRSection] {
        PRList.activity(passes: passes, when: { "w\(Int($0.timeIntervalSince(t0) / 60))" }, time: { "t\(Int($0.timeIntervalSince(t0) / 60))" })
    }
    // A group: the requests are its rows, and its passes go behind one closed line. A running pass above changes nothing.
    let grouped = sections([(pass(9, minute: 9, running: true), []), (pass(8, minute: 8), [asks, draft, used]), (pass(7, minute: 7), [asks, skip(15, "review requested; no checks")]),
                            (pass(6, minute: 6, error: "x"), []), (pass(5, minute: 5), [asks]), (pass(4, minute: 4), [asks])])
    let group = grouped[1]
    #expect(group.title == "w7 to t8" && group.note == "1 review request waits, 2 passes" && !group.folded)
    #expect(group.rows.map(\.title) == ["PR 12"] && group.rows[0].subtitle == "acme/api #12 · carol")
    #expect(group.rows[0].reasons == [Chip("Review requested", tone: .muted), Chip("CI running", tone: .running)])
    #expect(group.folds.map(\.label) == ["2 passes"] && !group.folds[0].open && group.folds[0].rows.map(\.subtitle) == ["3 skipped", "2 skipped"])
    // An older group stays as it was.
    #expect(grouped[3].folded && grouped[3].note == "2 passes, nothing to do" && grouped[3].folds.isEmpty && grouped[3].rows.count == 2)
    #expect(sections([(pass(8, minute: 8), [asks, skip(16, "review requested; CI failing")]), (pass(7, minute: 7), [])])[0].note == "2 review requests wait, 2 passes")

    // Alone, and an older one. The fold has only the other skips.
    let merge = record(.merge(pr(1), arguments: []))
    let alone = sections([(pass(8, minute: 8), [merge, asks, draft]), (pass(7, minute: 7), [merge, asks])])
    #expect(alone.map { $0.rows.map(\.title) } == [["PR 1 ABC-1", "PR 12"], ["PR 1 ABC-1"]])
    #expect(alone.map { $0.folds.map { $0.rows.map(\.title) } } == [[["PR 13"]], [["PR 12"]]])
    let only = try #require(sections([(pass(8, minute: 8), [asks])]).first)
    #expect(!only.folded && only.rows.count == 1 && only.folds.isEmpty)
    // With no waiting request in the newest pass, the older ones do not come up.
    let none = sections([(pass(8, minute: 8), [used]), (pass(7, minute: 7), [asks])])
    #expect(none.map(\.id) == ["passes 7"] && none[0].folded && none[0].note == "2 passes, nothing to do")

    // A merge from My PRs is no pass of the rules; a dry run is not a live pass.
    let manual = PassSummary(id: 9, started: t0.addingTimeInterval(540), finished: t0.addingTimeInterval(541), source: .app, trigger: .manual,
                             dryRun: false, error: nil, counts: [:])
    #expect(sections([(manual, [merge]), (pass(8, minute: 8), [asks])])[1].rows.map(\.title) == ["PR 12"])
    #expect(sections([(summary(8, dryRun: true), [asks])])[0].folded)
}
