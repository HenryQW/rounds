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

@Test func myPRsGroupByWhoActsAndSayEveryBlock() {
    var c = ConfigFields()
    var behind = pr(5, review: "REVIEW_REQUIRED"); behind.mergeStateStatus = "BEHIND"
    let sections = PRList.myPRs([pr(1), pr(2, rollup: "PENDING"), pr(3, review: "CHANGES_REQUESTED"), pr(4, draft: true, rollup: nil),
                                 pr(6, rollup: "FAILURE"), pr(7, review: "REVIEW_REQUIRED"), behind], config: c)
    // A red or orange first reason needs the user; a yellow or grey one waits on others (D32).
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
    #expect(needsYou[2].reasons == [Chip("Behind base", tone: .needsUser), Chip("Needs approval", tone: .waits)])
    // The mark is the first reason's tone and shape (D41): a conflict is red, not green for its CI.
    #expect(needsYou.map(\.mark.tone) == [.needsUser, .failed, .needsUser])
    // The session window draws the symbol of Needs you, and the pages draw its glyph on a tile.
    #expect(needsYou.map(\.mark.symbol) == ["exclamationmark.circle.fill", "xmark.circle.fill", "exclamationmark.circle.fill"])
    #expect(needsYou.map(\.mark.glyph) == ["exclamationmark", "xmark", "exclamationmark"] && needsYou[1].mark.name == "CI failing")
    #expect(waiting.map(\.mark.tone) == [.waits, .waits] && waiting[1].mark.name == "Needs approval")
    #expect(sections[1].rows[0].mark == .readyToMerge)
    // The merge sign means merged, and nothing else.
    #expect([RowMark.readyToMerge, .wouldMerge, .wouldMergeOff].allSatisfy { $0.symbol != RowMark.merged.symbol })
    var conflict = pr(8); conflict.mergeStateStatus = "DIRTY"
    let red = PRList.myPRs([conflict], config: c)[0].rows[0].mark
    #expect(red.tone == .failed && red.symbol == "exclamationmark.triangle.fill" && red.glyph == red.symbol && red.name == "Merge conflicts")
    #expect(waiting.map(\.reasons) == [[Chip("CI running", tone: .waits)], [Chip("Needs approval", tone: .waits)]])
    #expect(waiting[0].greyLine == "o/r #2 · into dev · 1 approval")
    // Ready and draft rows have no reason, so they say the CI state.
    #expect(sections[1].rows[0].words == [Chip("CI passing", tone: .ready)])
    #expect(sections[3].rows[0].words == [Chip("No checks", tone: .muted)])
    #expect(sections[3].rows[0].dimmed && sections[3].rows[0].greyLine == "o/r #4 · into dev" && sections[3].rows[0].mark == .draft)
    let drafts = PRList.myPRs([pr(1, draft: true, rollup: "PENDING"), pr(2, draft: true, rollup: "FAILURE")], config: c)[0].rows
    #expect(drafts.map(\.words) == [[Chip("CI running", tone: .waits)], [Chip("CI failing", tone: .failed)]] && drafts.allSatisfy { $0.mark == .draft })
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
    #expect(sections[1].rows[0].mark == .wouldApproveOff && sections[1].rows[0].subtitle == "acme/web #5 · bob")
    #expect(sections[1].rows[0].status == Chip("No checks", tone: .muted))
    #expect(sections[2].folded && sections[2].rows.map(\.subtitle) == ["acme/web #6 · carol"])
    #expect(sections[3].folded && sections[3].rows.map(\.subtitle) == ["o/r #2"])
    #expect(sections[3].rows[0].reasons == [Chip("Needs approval", tone: .waits)])

    let failed = PRList.dryRun([], config: c, error: "gh: HTTP 502", at: t0)
    #expect(failed.map(\.title) == ["Errors"])
    #expect(failed[0].rows[0].mark == .error && failed[0].rows[0].status == Chip("gh: HTTP 502", tone: .failed))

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

private func summary(dryRun: Bool = false, counts: [PassSummary.Kind: Int]) -> PassSummary {
    PassSummary(id: 1, started: t0, finished: t0.addingTimeInterval(2), source: .app, trigger: .schedule, dryRun: dryRun, error: nil,
                counts: counts)
}

@Test func reasonToneNamesWhoActs() {
    let cases: [(String, RowMark.Tone)] = [
        ("CI failing", .failed), ("merge conflicts", .failed), ("a check is not green", .failed),
        ("changes requested", .needsUser), ("Behind base", .needsUser), ("1 unresolved review thread", .needsUser),
        ("3 unresolved review threads", .needsUser), ("label ready-to-merge missing", .needsUser),
        ("unknown merge method FAST", .needsUser),
        ("CI running", .waits), ("Merge state not known yet", .waits), ("needs approval", .waits), ("no checks", .muted),
        ("blocked by branch protection", .waits), ("draft", .muted), ("no Auto Merge into main", .muted), ("base dev excluded", .muted),
        ("merge state HAS_HOOKS", .muted),
        ("CI not green yet", .muted), ("many unresolved review threads", .muted), ("", .muted),
    ]
    for (reason, tone) in cases { #expect(RowMark.Tone(reason: reason) == tone, "\(reason)") }
}

@Test func theCountsOfAPassKeepTheirOrder() {
    let s = summary(counts: [.error: 2, .skip: 3, .closed: 1, .wouldMerge: 1, .merged: 1, .wouldApprove: 1, .approved: 2])
    #expect(s.countsText == "2 approved, 1 would approve, 1 merged, 1 would merge, 1 closed, 3 skipped, 2 errors")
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
    #expect(row.reasons == [Chip("Merge conflicts", tone: .failed), Chip("Needs approval", tone: .waits)])
    // Search finds a reason that is not the first.
    #expect(PRSection.search(PRList.myPRs([p], config: ConfigFields()), "needs approval").first?.rows.count == 1)
}

@Test func aSkipKeepsEveryReasonThroughTheRecord() {
    var p = pr(6, rollup: "PENDING"); p.mergeStateStatus = "BEHIND"
    var c = ConfigFields(); c.merge.enabled = true
    let plan = Pass.plan(GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [p], approveCandidates: []), config: c)
    guard case .skip(_, _, let reason, _) = plan.first else { Issue.record("no skip"); return }
    #expect(reason == "behind base; CI running")
    #expect(Chip.reasons(reason) == [Chip("Behind base", tone: .needsUser), Chip("CI running", tone: .waits)])
    // A record from before D30 has one reason.
    #expect(Chip.reasons("needs approval") == [Chip("Needs approval", tone: .waits)])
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
    #expect(ok.state == "Running" && ok.next == "Next pass in 2 min" && ok.tone == .ready && ok.word == "Running")
    // A pass with only skips shows them; the day is left out for a pass of today.
    #expect(ok.last.hasSuffix(" · 31 skipped") && !ok.last.contains("2026"))
    // The skips give way to what the pass did. In the one line, the time gives way next.
    let did = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: nil,
                         last: summary([.approved: 2, .merged: 1, .skip: 5]))
    #expect(did.last.hasSuffix(" · 2 approved, 1 merged") && did.briefs == [did.last, "2 approved, 1 merged"])
    // The page Automation has the room for the skips.
    #expect(did.page.hasPrefix("Next pass in 2 min · Last pass ") && did.page.hasSuffix(" · 2 approved, 1 merged, 5 skipped"))
    // An older pass keeps its day, not its counts.
    let later = StatusLine(isOn: false, passRunning: false, due: due, now: now.addingTimeInterval(3 * 86400), problem: nil, recordError: nil,
                           last: summary([.merged: 1]))
    #expect(later.briefs.count == 2 && later.briefs[1].hasPrefix("Last pass ") && later.briefs[0].hasSuffix(" · 1 merged"))
    let stopped = StatusLine(isOn: false, passRunning: false, due: due, now: now, problem: nil, recordError: nil, last: nil)
    #expect(stopped.state == "Stopped" && stopped.next == nil && stopped.briefs == ["No passes yet"] && stopped.tone == .muted)
    #expect(stopped.page == "No rule runs until you start · No passes yet" && stopped.word == "Stopped")
    // The one line shows the pass in progress in place of the last pass.
    let running = StatusLine(isOn: true, passRunning: true, due: due, now: now, problem: nil, recordError: nil, last: summary([.skip: 1]))
    #expect(running.briefs == ["Pass in progress"] && running.tone == .running)
    // The user must sign in, so that is orange, also after a failed pass. A gh error, the record and a failed pass are red.
    // The gh warning replaces the state, and the one line has no detail.
    let noGH = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: "Not signed in to GitHub CLI", needsUser: true, recordError: nil,
                          last: summary([.skip: 1], error: "offline"))
    #expect(noGH.state == "Not signed in to GitHub CLI" && noGH.next == nil && noGH.briefs.isEmpty && noGH.tone == .needsUser)
    #expect(noGH.page.hasPrefix("Not signed in to GitHub CLI · Last pass ") && noGH.page.hasSuffix(" · Failed: offline") && noGH.word == noGH.state)
    #expect(StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: GitHubState.notSignedInText, needsUser: true, recordError: nil, last: nil).word
            == "Needs Sign-In")
    #expect(StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: "gh error", recordError: nil, last: nil).tone == .failed)
    for (isOn, word) in [(true, "Pass Failed"), (false, "Stopped, failed")] {
        let failed = StatusLine(isOn: isOn, passRunning: false, due: due, now: now, problem: nil, recordError: nil, last: summary([.error: 1], error: "offline"))
        #expect(failed.tone == .failed && failed.state == word && failed.word == word)
    }
    // A record that cannot be read says nothing on the last pass.
    let locked = StatusLine(isOn: true, passRunning: false, due: due, now: now, problem: nil, recordError: "locked", last: summary([:], error: "offline"))
    #expect(locked.last == "Cannot read the record: locked" && locked.state == "Running" && locked.word == "Record Error" && locked.tone == .failed)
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
    #expect(dry[0].rows[0].mark == .wouldAsk && dry[0].rows[0].subtitle == "acme/web #5 · bob")
    #expect(dry[0].rows[0].status == Chip("CI passing", tone: .ready))
    #expect(dry[0].rows[0].reasons.map(\.text) == chips)
    let fold = PRList.dryRunSection(dry, id: 7, finished: "x").folds[0]
    #expect(fold.label == "1 would ask bot:Checker to review" && fold.open)
    c.approve.enabled = false
    let off = PRList.dryRun([action], config: c, error: nil, at: t0)[0]
    #expect(off.rows[0].mark == .wouldAskOff && off.note == "Auto Review is off" && off.noteTarget == "auto-approve")

    #expect(summary(dryRun: true, counts: [.wouldAsk: 2]).countsText == "2 would ask to review")
}
