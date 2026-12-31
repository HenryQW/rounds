import AutoGitCore
import RoundsUI
import SwiftUI

/// A setting that Show Setting of a flow chart scrolls to; the raw value is `FlowChart.Part.setting`.
enum FlowSetting: String, CaseIterable {
    case routes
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

extension FlowChart {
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

    static let waits = Self("hourglass", .waits, "Waits", phrase: "The next pass checks it again.")
    static let notLookedAt = Self("eye.slash.fill", .skipped, "Not looked at", phrase: "The search on GitHub leaves the PR out, so Activity does not show it.")
    static let skipped = Self("forward.fill", .skipped, "Skipped", phrase: "House Rules does nothing with the PR in this pass. A dry run in Activity shows the reason.")
    fileprivate static let noNotice = Self("forward.fill", .skipped, "No notice", phrase: "House Rules sends nothing.")
    fileprivate static let notSent = Self("exclamationmark.triangle.fill", .failed, "Not sent", phrase: "House Rules does not try again. Last Call shows it, with Send Again.")

    static func outcome(_ tone: RowMark.Tone) -> Self {
        switch tone {
        case .failed: Self("exclamationmark.triangle.fill", .failed, "Failed", phrase: "A check failed, or the PR has a merge conflict. Each pass checks it again.")
        case .needsUser: Self("exclamationmark.circle.fill", .needsYou, "Needs you", phrase: "The PR cannot merge until you act. Each pass checks it again.")
        case .running, .ready, .muted, .merged, .waits: .waits
        }
    }
}
