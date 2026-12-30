import AutoGitCore
import RoundsUI
import SwiftUI

/// A setting that Show Setting of a flow chart scrolls to; the raw value is `FlowChart.Part.setting`.
enum FlowSetting: String, CaseIterable {
    case autoReview, reviewer, skipDrafts, requireCI, authors, requestAuthors, owners, repos, excludeBases, skipKeywords, skipPaths
    case autoMerge, staging, noChecks, requireLabel, deleteBranch, mergeBases, routes
}

/// What Show Setting points at: `shown` gets the keyboard focus, whose ring marks it, and then the VoiceOver focus.
struct FlowFocus {
    let shown: FlowSetting?
    let keyboard: FocusState<FlowSetting?>.Binding
    let spoken: AccessibilityFocusState<FlowSetting?>.Binding
}

extension View {
    /// The place that Show Setting scrolls to and marks. The view that takes the focus is behind the setting and only there
    /// while it shows, so Tab and a click work on the controls as before.
    func flowSetting(_ setting: FlowSetting, _ focus: FlowFocus) -> some View {
        background {
            if focus.shown == setting {
                Color.clear.focusable().focused(focus.keyboard, equals: setting).accessibilityLabel("Setting of the chart")
                    .onAppear { DispatchQueue.main.async { focus.keyboard.wrappedValue = setting } }
            }
        }
        .id(setting).accessibilityFocused(focus.spoken, equals: setting)
    }
}

/// The charts of the settings pages. The rules decide (`Pass.plan`, `MergeCheck.blocks`, `EventSettings`); this file gives
/// the words.
extension FlowChart {
    /// The chart of Auto Review: the search on GitHub (`GitHubData.searchFields`), then the rules in the order of `Pass.plan`.
    static func autoReview(_ c: ConfigFields) -> FlowChart {
        let s = c.approve, off = !Pass.approveRuns(s, includeOff: false), asksBot = !s.reviewer.isEmpty
        let bot = s.needsBot ? "The bot" : botName(s.reviewer)
        func or(_ list: [String]) -> String { list.formatted(.list(type: .or)) }
        /// The names when they fit, else their count.
        func short(_ list: [String], _ unit: String, fit: Int = 10) -> String {
            let names = list.joined(separator: ", ")
            return names.count <= fit ? names : "\(list.count) \(unit)\(list.count == 1 ? "" : "s")"
        }
        /// `value` is nil for a check that the settings turn off.
        func check(_ symbol: String, _ title: String, _ value: String?, _ exits: [Exit], only: Int? = nil, setting: FlowSetting? = nil, _ phrase: String) -> Check {
            Check(Part(symbol, .check, title, value ?? "Off", phrase: phrase, isOff: off || value == nil, setting: setting), exits: exits, only: only)
        }
        func skipped(_ reasons: String...) -> [Exit] { [Exit(.skipped, reasons.joined(separator: ", "))] }

        var checks = [
            check("building.2.fill", "Owner", s.owners.isEmpty ? nil : short(s.owners, "owner"), [Exit(.notLookedAt, "other owner")], setting: .owners,
                  s.owners.isEmpty ? "A PR in a repo of each owner passes." : "The owner of the repo is \(or(s.owners))."),
            check("calendar", "Age", "Under 72 h", [Exit(.notLookedAt, "older than 72\u{a0}h")], "The PR was created in the last 72 hours."),
            check("person.fill", "Author", "Not you", skipped("your own PR"), "The PR is not yours."),
            check("checkmark.seal.fill", "Approval", s.readsRequests ? "Needed" : nil,
                  skipped("you approved it already", "has enough approvals", "you asked for changes", "you have a review in progress", "request time not known"),
                  only: 1, s.readsRequests ? "The PR still needs your review: it does not have enough approvals, you did not approve it or ask for changes, and you have no review in progress."
                      : "Auto Review looks at no review request."),
            check("folder.fill", "Repos", s.repos.isEmpty ? nil : short(s.repos, "repo"), skipped("repository not in the list"), setting: .repos,
                  s.repos.isEmpty ? "A PR in each repo passes." : "The repo of the PR is \(or(s.repos))."),
            check("pencil", "Draft", s.skipDrafts ? "No" : nil, skipped("draft"), setting: .skipDrafts, s.skipDrafts ? "The PR is not a draft." : "A draft passes too."),
            check("arrow.triangle.branch", "Base", s.excludeBases.isEmpty ? nil : s.excludeBases.count == 1 && s.excludeBases[0].count <= 8 ? "Not \(s.excludeBases[0])" : "\(s.excludeBases.count) excluded",
                  skipped(s.excludeBases.count == 1 ? "base \(s.excludeBases[0]) excluded" : "base excluded"), setting: .excludeBases,
                  s.excludeBases.isEmpty ? "A PR into each base branch passes." : "The PR does not go into \(or(s.excludeBases))."),
            check("text.magnifyingglass", "Keyword", s.skipKeywords.isEmpty ? nil : s.skipKeywords.count == 1 && s.skipKeywords[0].count <= 8 ? "No \(s.skipKeywords[0])" : short(s.skipKeywords, "word", fit: 0),
                  skipped("keyword in the title or body"), setting: .skipKeywords,
                  s.skipKeywords.isEmpty ? "The title and the body can have each word." : "The title and the body do not have \(or(s.skipKeywords.map { "\"\($0)\"" })), in any case."),
            check("hammer.fill", "CI", s.requireCIGreen ? "Green" : nil,
                  [Exit(.waits, ([.ciRunning] + (s.approveWithoutChecks ? [] : [.noChecks]) + [MergeBlock.ciFailing]).map(\.text).joined(separator: ", "))], setting: .requireCI,
                  s.requireCIGreen ? greenCI(noChecks: s.approveWithoutChecks) : "The PR passes with each state of CI."),
        ]
        // A pattern with "!" takes files out, so it is no path of its own.
        let patterns = s.skipPaths.filter { !$0.hasPrefix("!") }, exceptions = s.skipPaths.filter { $0.hasPrefix("!") }
        let paths = (patterns.isEmpty ? "none, because the list has exceptions only" : or(patterns)) + (exceptions.isEmpty ? "" : ". Exceptions: \(exceptions.joined(separator: ", "))")
        if asksBot {
            let once = (s.authors.isEmpty ? [] : ["this commit and base of the PR"]) + (s.readsRequests ? ["this request"] : [])
            checks.append(check("bell.badge.fill", "Review", "New", skipped("already sent", "queued", "\(Events.maxTries) tries failed"),
                                "The bot was not asked about \(or(once)) before. A review that was sent does not wait for CI."))
            if !s.skipPaths.isEmpty {
                checks.append(check("flag.fill", "Risk paths", "Flagged", [], setting: .skipPaths,
                                    "These files do not stop a PR. The bot gets the names of the changed files that match, 20 at most. Paths: \(paths)."))
            }
        } else if !s.skipPaths.isEmpty {
            let hit = patterns.isEmpty ? [] : ["changes a skip path"]
            checks.append(check("doc.fill", "Skip paths", patterns.isEmpty ? "None" : short(patterns, "path", fit: 0),
                                [Exit(.skipped, (hit + ["files not known", "over 100 files"]).joined(separator: ", "))], setting: .skipPaths,
                                "The PR changes no skip path. House Rules reads 100 files of a PR, so a PR with more does not pass. Paths: \(paths)."))
        }

        let approves = "House Rules approves the PR with your GitHub login."
        let once = [s.authors.isEmpty ? nil : "commit", s.readsRequests ? "request" : nil].compactMap(\.self).joined(separator: " or ")
        let asked = [s.authors.isEmpty ? nil : "one time for each head commit and base", s.readsRequests ? "one time for each review request" : nil]
            .compactMap(\.self).joined(separator: ", and ")
        let waits = c.events.command.isEmpty ? " The event command is empty, so each review waits."
            : Orca.isOrca(c.events.command) ? " While Orca is not running, the reviews wait." : ""
        return FlowChart(
            starts: [
                Part("person.2.fill", .start, "Authors: \(s.authors.isEmpty ? "none" : short(s.authors, "user", fit: 22))", s.authors.isEmpty ? "Off" : "Each open PR, until you review it",
                     phrase: s.authors.isEmpty ? "The list Authors is empty."
                         : "House Rules looks at each open PR of \(or(s.authors)) until \(asksBot ? "you or the bot reviews it. A PR comes back with a new commit after the bot asked for changes" : "you review it").",
                     isOff: off || s.authors.isEmpty, setting: .authors),
                Part("person.badge.clock.fill", .start, "Requests: \(s.requestAuthors.isEmpty ? "none" : short(s.requestAuthors, "user", fit: 22))",
                     s.requestAuthors.isEmpty ? "Off" : asksBot ? "Only when you are asked by name" : "No effect with Approve It",
                     phrase: s.requestAuthors.isEmpty ? "The list Authors on request is empty."
                         : asksBot ? "House Rules looks at an open PR of \(or(s.requestAuthors)) when you are asked by name for a review, also when you reviewed it before. A request to a team does not count."
                         : "House Rules does not look at review requests, because Approve It is picked.",
                     isOff: off || !s.readsRequests, setting: .requestAuthors),
            ],
            clock: off ? stopped(s) : everyPass(c),
            note: "The first check that fails gives the reason.",
            checks: checks,
            end: asksBot
                ? Part("sparkles", .done, bot, s.needsBot ? "Not picked yet" : c.events.command.isEmpty ? "Each review waits" : "Once for each \(once)",
                       phrase: "House Rules asks \(s.needsBot ? "the bot" : bot) to review the PR\(asked.isEmpty ? "" : ", \(asked)"). It approves nothing.\(waits)", isOff: off, setting: .reviewer)
                : Part("checkmark", .done, "Approve It", "House Rules approves", phrase: approves, isOff: off, setting: .reviewer),
            other: asksBot
                ? Part("checkmark", .done, "Approve It", "Not picked", phrase: "With Approve It, \(approves)", isOff: true, setting: .reviewer)
                : Part("sparkles", .done, "Ask a Bot", "Not picked", phrase: "With Ask a Bot to Review It, House Rules approves nothing and an Orca bot reviews the PR.", isOff: true, setting: .reviewer))
    }

    /// Why Auto Review does not run (`Pass.approveRuns`): the words and the order of `StartPlan`.
    private static func stopped(_ s: ApproveSettings) -> Part {
        func part(_ title: String, _ detail: String, _ phrase: String, _ setting: FlowSetting) -> Part {
            Part("clock.fill", .start, title, detail, phrase: "\(title), so it \(phrase).", isOff: true, setting: setting)
        }
        if !s.enabled { return part("Auto Review is off", "The chart shows what it does when it is on", "approves nothing and asks nobody", .autoReview) }
        if s.authors.isEmpty && !s.readsRequests { return part("Auto Review has no authors", "Add one to the list Authors", "looks at no PR", .authors) }
        return part("Auto Review has no bot", "Pick one in the row Bot", "approves nothing and asks nobody", .reviewer)
    }

    private static func everyPass(_ c: ConfigFields) -> Part {
        Part("clock.fill", .start, "Every \(c.intervalMinutes) min", "while House Rules is started",
             phrase: "A pass runs every \(c.intervalMinutes == 1 ? "minute" : "\(c.intervalMinutes) minutes") while House Rules is started. The Schedule page sets the time.")
    }

    fileprivate static func greenCI(noChecks: Bool) -> String { "CI is green. A PR with no checks \(noChecks ? "counts as green" : "is not green")." }

    /// The chart of Auto Merge: its checks are those of `MergeRules.blocks`.
    static func autoMerge(_ c: ConfigFields) -> FlowChart {
        let s = c.merge, off = !s.enabled
        let checks = MergeCheck.allCases.compactMap { check -> Check? in
            let blocks = check.blocks(for: s)
            guard !blocks.isEmpty || check == .label else { return nil }
            var part = check.part(s)
            part.isOff = off || blocks.isEmpty
            return Check(part, exits: exits(blocks, s))
        }
        return FlowChart(
            starts: [Part("person.fill", .start, "Your open PRs", "Each one, by itself", phrase: "Auto Merge checks each of your open PRs.", isOff: off)],
            clock: off
                ? Part("clock.fill", .start, "Auto Merge is off", "The chart shows what it does when it is on",
                       phrase: "Auto Merge is off. It merges no PR.", isOff: true, setting: .autoMerge)
                : everyPass(c),
            note: "My PRs shows every reason\(off ? "" : ", and each pass checks again").",
            checks: checks,
            end: Part("arrow.triangle.merge", .merged, "Merged", "With the method of the repo",
                      phrase: "House Rules merges the PR with the method of its repo. When GitHub refuses the merge, the PR stays open.", isOff: off),
            next: Part("trash.fill", .merged, "Delete the branch", s.deleteBranch ? "After the merge" : "",
                       phrase: s.deleteBranch ? "After the merge, House Rules deletes the branch." : "House Rules keeps the branch.",
                       isOff: off || !s.deleteBranch, setting: .deleteBranch))
    }

    /// One exit for each outcome. The tone of a reason gives the outcome, as in My PRs.
    private static func exits(_ blocks: [MergeBlock], _ s: MergeSettings) -> [Exit] {
        blocks.reduce(into: []) { out, block in
            let outcome = Part.outcome(RowMark.Tone(reason: block.text)), reason = block.chartReason(s)
            if let i = out.firstIndex(where: { $0.outcome == outcome }) {
                out[i].reason += ", " + reason
            } else {
                out.append(Exit(outcome, reason))
            }
        }
    }

    /// The chart of the Workflow page: `Events.decision` for a blocked PR, then the route, then `EventSweep`.
    static func workflow(_ c: ConfigFields) -> FlowChart {
        let e = c.events
        let reached = e.reachedRoutes
        let on = reached.filter(\.enabled)
        func kinds(_ r: EventRoute) -> [EventKind] { EventKind.routable.filter(r.events.contains) }
        let sending = on.filter { !kinds($0).isEmpty }
        let bots = sending.map(\.recipient).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.map(botName)
        // No owner first: Add Owner writes the command too.
        let why = e.routes.isEmpty ? "No owner is in the list" : e.command.isEmpty ? "The event command is empty"
            : on.isEmpty ? "Each route that gets a PR is off" : sending.isEmpty ? "No route sends an event" : nil
        let off = why != nil

        let names = reached.map(\.name), owners = reached.allSatisfy(\.isOwner)
        let offNames = reached.filter { !$0.enabled }.map(\.name)
        let picksAll = on.allSatisfy { kinds($0) == EventKind.routable }
        func check(_ symbol: String, _ title: String, _ detail: String, _ exits: [Exit], only: Int? = nil, setting: FlowSetting? = nil, _ phrase: String) -> Check {
            Check(Part(symbol, .check, title, detail, phrase: phrase, isOff: off, setting: setting), exits: exits, only: only)
        }
        let blocked = 1
        var checks = [
            check("pencil", "Draft", "No", [Exit(.noNotice, "draft")], only: blocked, "The PR is not a draft."),
            check("hammer.fill", "CI", "Ended", [Exit(.waits, "CI running, merge state not known yet")], only: blocked,
                  "CI ended, and GitHub knows the merge state."),
            check("exclamationmark.bubble.fill", "Reason", "To fix",
                  [Exit(.noNotice, c.merge.enabled ? "nothing to fix, not for Auto Merge" : "no failing CI or merge conflict")], only: blocked,
                  "CI failed or the PR has a merge conflict." + (c.merge.enabled
                      ? " For a PR for Auto Merge, each other reason counts too, but not a missing label of its base or a pause of staging. Such a PR is approved\(c.merge.requireLabel.isEmpty ? " and goes into a base branch" : ", goes into a base branch and has the required label")." : "")),
            check("building.2.fill", "Owner", names.isEmpty ? "None" : names.count == 1 ? names[0] : "\(names.count) \(owners ? "owners" : "routes")",
                  [Exit(.noNotice, owners ? "other owner" : "other repo or base")], setting: .routes,
                  names.isEmpty ? "The PR has a route. The list has none." : "The PR is of \(names.formatted(.list(type: .or)))."),
            check("switch.2", "Route", offNames.isEmpty ? "On" : "\(on.count) of \(reached.count) on",
                  offNames.isEmpty ? [] : [Exit(.noNotice, "route off")], setting: .routes,
                  "The route of the PR is on." + (offNames.isEmpty ? "" : " Off: \(offNames.joined(separator: "; ")).")),
            check("checklist", "Event", picksAll ? "All" : "Picked", picksAll ? [] : [Exit(.noNotice, "event not picked")], setting: .routes,
                  "The route sends this event."),
            check("bell.badge.fill", "Notice", "New", [Exit(.noNotice, "already told")], "The state of the PR changed since its last notice."),
        ]
        if Orca.isOrca(e.command) {
            checks.append(check("power", "Orca", "Running", [Exit(.waits, "Orca not running or not found")],
                                "Orca is running. Until then, House Rules keeps the notice and uses no try."))
        }
        checks.append(check("paperplane.fill", "Send", "\(Events.maxTries) tries", [Exit(.notSent, "\(Events.maxTries) tries failed")],
                            "The event command gets the notice. A try that fails runs again after the next pass, \(Events.maxTries) tries in total."))
        return FlowChart(
            starts: [Part("arrow.triangle.merge", .merged, "Merged", "House Rules merged your PR",
                          phrase: "House Rules merged your PR, in a pass or with Merge in My PRs.", isOff: off),
                     Part("exclamationmark.circle.fill", .needsYou, "Blocked", "Your PR cannot merge",
                          phrase: "A pass found an open PR of yours that cannot merge.", isOff: off),
                     Part("exclamationmark.triangle.fill", .failed, "Merge failed", "The merge gave an error",
                          phrase: "House Rules tried to merge your PR, and GitHub gave an error.", isOff: off)],
            clock: why.map { Part("clock.fill", .start, "Nothing is sent", $0, phrase: "\($0), so House Rules sends no notice about your PRs.", isOff: true, setting: .routes) }
                ?? Part("clock.fill", .start, "After each pass", "and after each merge from My PRs",
                        phrase: "House Rules sends the notices after each pass and after each merge from My PRs."),
            note: "One notice for each change of state.",
            checks: checks,
            end: off
                ? Part("sparkles", .done, "Orca bot", "The bot of the route", phrase: "The bot of the route gets the notice.", isOff: true, setting: .routes)
                : Part("sparkles", .done, bots.count == 1 ? bots[0] : "\(bots.count) bots",
                       bots.count > 1 ? "The bot of the route gets it" : sending.count == 1 ? "The bot of \(sending[0].name) gets it" : "The bot of \(sending.count) routes gets it",
                       phrase: sending.map { "\(botName($0.recipient)) gets the notices of \($0.name): \(kinds($0).map(\.title).joined(separator: ", "))." }.joined(separator: " "),
                       setting: .routes))
    }

    private static func botName(_ recipient: String) -> String {
        recipient.hasPrefix("bot:") ? String(recipient.dropFirst(4)) : recipient
    }
}

extension FlowChart.Part {
    fileprivate init(_ symbol: String, _ role: FlowChart.Role, _ title: String, _ detail: String, phrase: String, isOff: Bool = false, setting: FlowSetting?) {
        self.init(symbol, role, title, detail, phrase: phrase, isOff: isOff, setting: setting?.rawValue)
    }

    fileprivate static let waits = Self("hourglass", .waits, "Waits", phrase: "The next pass checks it again.")
    fileprivate static let notLookedAt = Self("eye.slash.fill", .skipped, "Not looked at", phrase: "The search on GitHub leaves the PR out, so Activity does not show it.")
    fileprivate static let skipped = Self("forward.fill", .skipped, "Skipped", phrase: "House Rules does nothing with the PR in this pass. A dry run in Activity shows the reason.")
    fileprivate static let noNotice = Self("forward.fill", .skipped, "No notice", phrase: "House Rules sends nothing.")
    fileprivate static let notSent = Self("exclamationmark.triangle.fill", .failed, "Not sent", phrase: "House Rules does not try again. Last Call shows it, with Send Again.")

    fileprivate static func outcome(_ tone: RowMark.Tone) -> Self {
        switch tone {
        case .failed: Self("exclamationmark.triangle.fill", .failed, "Failed", phrase: "A check failed, or the PR has a merge conflict. Each pass checks it again.")
        case .needsUser: Self("exclamationmark.circle.fill", .needsYou, "Needs you", phrase: "The PR cannot merge until you act. Each pass checks it again.")
        case .running, .ready, .muted, .merged, .waits: .waits
        }
    }
}

extension MergeBlock {
    /// The reason in the chart: the text of My PRs, without the values that only a PR has.
    func chartReason(_ s: MergeSettings) -> String {
        switch self {
        case .base: s.bases.isEmpty ? "no base branch" : "other base"
        case .stagingPaused: "staging paused"
        case .unresolvedThreads: "open thread"
        case .missingLabel: "label missing"
        case .missingBaseLabel: "base label missing"
        case .unknownMethod: "unknown method"
        case .draft, .ciFailing, .ciRunning, .noChecks, .notApproved, .mergeState: text
        }
    }
}

extension MergeCheck {
    fileprivate func part(_ s: MergeSettings) -> FlowChart.Part {
        func part(_ symbol: String, _ title: String, _ detail: String, _ phrase: String, _ setting: FlowSetting? = nil) -> FlowChart.Part {
            FlowChart.Part(symbol, .check, title, detail, phrase: phrase, setting: setting)
        }
        switch self {
        case .draft: return part("pencil", "Draft", "No", "The PR is not a draft.")
        case .staging:
            return part("pause.fill", "Staging", "Not staging", "The base is not staging, because automatic merges into staging are paused."
                + (Set(s.bases) == [MergeSettings.stagingBase] ? " No PR can pass now, because staging is the only base branch." : ""), .staging)
        case .base:
            let all = s.bases.joined(separator: ", ")
            return part("arrow.triangle.branch", "Base", s.bases.isEmpty ? "No PR passes" : s.bases.count > 2 ? "\(s.bases.count) branches" : all,
                        s.bases.isEmpty ? "No PR can pass, because the list of base branches is empty."
                            : "The PR goes into \(s.bases.formatted(.list(type: .or))).", .mergeBases)
        case .ci:
            return part("hammer.fill", "CI", "Green", FlowChart.greenCI(noChecks: s.allowWithoutChecks), .noChecks)
        case .approval:
            return part("checkmark.seal.fill", "Approval", "Approved", "GitHub says that the PR is approved. A repo that needs no review does not give this.")
        case .mergeState:
            return part("arrow.trianglehead.2.clockwise", "State", "Clean", "The merge state on GitHub is clean. Each other state stops the merge.")
        case .threads: return part("text.bubble.fill", "Threads", "None", "The PR has no unresolved review thread on the current code.")
        case .label:
            return part("tag.fill", "Label", s.requireLabel.isEmpty ? "Off" : s.requireLabel,
                        s.requireLabel.isEmpty ? s.basesWithOwnLabel.isEmpty ? "Auto Merge asks for no label." : "No label is needed for each base branch. The next check has the label of a base." : "The PR has the label \(s.requireLabel).", .requireLabel)
        case .baseLabel:
            let own = s.basesWithOwnLabel
            return part("tag.square.fill", "By base", own.count == 1 ? own[0].label : "\(own.count) labels",
                        own.map { "A PR into \($0.base) has the label \($0.label)." }.joined(separator: " "), .mergeBases)
        case .method: return part("arrow.triangle.merge", "Method", "Known", "The merge method of the repo is merge, squash or rebase.")
        }
    }
}
