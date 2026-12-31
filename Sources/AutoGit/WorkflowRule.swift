import AutoGitCore
import RoundsUI

/// The Workflow page as two steps: what gives a notice, and the bot of each owner. `Events` and the routes decide.
struct WorkflowRule: Equatable {
    /// A row of When.
    struct Event: Equatable {
        struct Text: Equatable {
            var head = ""
            let text: String
        }

        let kind: EventKind
        let texts: [Text]
        var help = ""
    }

    /// The way to the bot of one route: green goes, yellow waits for Orca, red is a last try that failed, dashed is off.
    struct Line: Equatable {
        let way: RuleStep.Part
        let status: RouteStatus
        /// An earlier route takes each PR of this one.
        let isHidden: Bool
    }

    let events: [Event]
    let when: RuleStep
    let tell: RuleStep
    /// Why no notice about the user's PRs is sent; nil when a bot can get one.
    let nothing: String?
    /// How a PR finds its bot.
    let order: String
    let lines: [Line]

    init(_ c: ConfigFields, orca: Orca.State? = nil, notices: [EventNotice] = [], tests: [String: RouteStatus] = [:]) {
        let routes = c.events.routes, orcaWaits = orca == .notRunning || orca == .notInstalled
        let reached = routes.indices.filter(c.events.isReached)
        let on = reached.filter { routes[$0].enabled }
        let sending = on.filter { !routes[$0].sends.isEmpty }
        let nothing: String? = routes.isEmpty ? "Empty: none. No bot gets a notice about your PRs."
            : c.events.command.isEmpty ? "The event command is empty, so no bot gets a notice about your PRs."
            : on.isEmpty ? "Each owner that gets a PR is off, so no bot gets a notice about your PRs."
            : sending.isEmpty ? "No owner that gets a PR and is on has an event, so no bot gets a notice about your PRs."
            : nil

        let ownersOnly = routes.allSatisfy(\.isOwner)
        order = ownersOnly ? "Each PR goes to the bot of its owner, after a pass or a merge from My PRs."
            : "A PR goes to the first line that fits it, from top to bottom, also when that line is off."
        lines = routes.indices.map { i in
            let status = Events.status(of: i, routes: routes, notices: notices, orcaWaits: orcaWaits, test: tests[WorkflowModel.key(routes[i])])
            let isOff = nothing != nil || !sending.contains(i)
            let role: RuleStep.Role = switch status {
            case _ where isOff: .done
            case _ where orcaWaits: .waits
            case .failed, .test(_, _?): .failed
            default: .done
            }
            return Line(way: RuleStep.Part("sparkles", role, routes[i].botName, isOff: isOff), status: status, isHidden: !reached.contains(i))
        }

        let s = c.merge, blocks = MergeCheck.allCases.flatMap { $0.blocks(for: s) }
        func words(_ tells: Events.Tells) -> [String] {
            blocks.filter { Events.tells($0) == tells && $0 != .draft }.map(\.noticeReason).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        let forAutoMerge = s.enabled && !s.bases.isEmpty
        let anyPR = words(.anyPR), auto = words(.autoMergePR)
        // The long one last.
        let more = auto.filter { $0 != MergeBlock.notGreen } + auto.filter { $0 == MergeBlock.notGreen }
        var blocked = Event(kind: .blocked, texts: [.init(head: "Any PR of yours:", text: Self.list(anyPR, "or") + ".")])
        if forAutoMerge {
            blocked = Event(kind: .blocked, texts: blocked.texts + [.init(head: "A PR for Auto Merge:", text: "also \(Self.list(more, "or")).")],
                            help: "A PR for Auto Merge is approved" + (s.requireLabel.isEmpty ? " and goes into a base branch of Auto Merge."
                                : ", goes into a base branch of Auto Merge and has the label \(s.requireLabel).")
                                // `MergeRules.blocks` drops these two beside another block, and a missing base label never tells.
                                + (s.basesWithOwnLabel.isEmpty ? "" : " While it waits for the label of its base, \"blocked by branch protection\" and \"\(MergeBlock.notGreen)\" give no notice."))
        }
        events = [Event(kind: .merged, texts: [.init(text: "House Rules merged your PR, in a pass or from My PRs.")]), blocked,
                  Event(kind: .mergeFailed, texts: [.init(text: "House Rules tried to merge your PR, and GitHub gave an error.")])]

        func step(_ symbol: String, _ role: RuleStep.Role, _ name: String, _ outcomes: [RuleStep.Outcome]) -> RuleStep {
            RuleStep(RuleStep.Part(symbol, role, name, isOff: nothing != nil), nothing == nil ? outcomes : [])
        }
        func outcome(_ part: RuleStep.Part, _ reasons: [String]) -> RuleStep.Outcome { .init(part, reasons.joined(separator: ", "), reasons: reasons) }
        let other = forAutoMerge ? "only another reason: \(words(.never).joined(separator: ", "))" : "only a reason other than \(Self.list(anyPR, "and"))"
        when = step("bell.badge.fill", .start, "When", [
            .init(.noNotice, "already told, draft, or \(other)", reasons: ["already told", "draft", other]),
            outcome(.waits, ["blocked while CI runs or the merge state is not known yet"]),
        ])
        tell = step("sparkles", .done, "Tell", [
            outcome(.noNotice, [ownersOnly ? "other owner" : "other repo or base"] + (on.count < reached.count ? ["owner off"] : [])
                + (on.contains { routes[$0].sends != EventKind.routable } ? ["event not picked"] : [])),
        ] + (Orca.isOrca(c.events.command) ? [outcome(.waits, ["Orca not running or not found"])] : [])
            + [.init(.notSent, "\(Events.maxTries) tries failed. Last Call shows it.", reasons: ["\(Events.maxTries) tries failed"])])
        self.nothing = nothing
    }

    private static func list(_ words: [String], _ last: String) -> String {
        words.count < 3 ? words.joined(separator: " \(last) ") : words.dropLast().joined(separator: ", ") + ", \(last) \(words.last!)"
    }
}

extension EventRoute {
    var sends: [EventKind] { EventKind.routable.filter(events.contains) }

    var botName: String { Orca.name(of: recipient) }
}

extension Orca {
    /// "Builder" of "bot:Builder"; another recipient as it is.
    static func name(of recipient: String) -> String { recipient.hasPrefix("bot:") ? String(recipient.dropFirst(4)) : recipient }
}
