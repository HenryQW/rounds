import Foundation

extension EventKind {
    public var title: String {
        switch self {
        case .merged: "Merged"
        case .blocked: "Blocked"
        case .mergeFailed: "Merge failed"
        case .test: "Test"
        case .review: "Review"
        }
    }

    /// The kind inside a sentence: "merged SleekFlow/api#12".
    public var words: String { title.lowercased() }
}

extension EventRoute {
    /// The owner of an `owner/*` route, else the repo as it is, with its base: the name of the route in Settings.
    public var name: String {
        let who = repo.hasSuffix("/*") ? String(repo.dropLast(2)) : repo
        return base.map { "\(who), base \($0)" } ?? who
    }

    /// A route that the Add Owner sheet made: each repo of one owner, any base. Edit keeps the keys of another route.
    public var isOwner: Bool { repo.hasSuffix("/*") && base == nil }
}

/// The status line of one route in Settings (the Workflow page), from the stored notices of the PRs that it takes.
public enum RouteStatus: Equatable, Sendable {
    case none
    case off(owner: String)
    /// Orca is not running, and `count` notices wait for it.
    case waiting(count: Int)
    case sent(at: Date, kind: EventKind, ref: String)
    /// The last try failed; `tries` of `Events.maxTries`.
    case failed(at: Date, kind: EventKind, ref: String, error: String, tries: Int)
    /// Send Test in this session: nil error when the program exited with 0.
    case test(at: Date, error: String?)

    static func firstLine(_ error: String) -> String {
        let line = error.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty || line.hasSuffix(".") ? line : line + "."
    }

    /// The line in the row. `when` gives the time of a send, as "today 13:20".
    public func text(when: (Date) -> String) -> String? {
        switch self {
        case .none: nil
        case .off(let owner): "Off: no notices for \(owner)."
        case .waiting(let n): "Waiting for Orca: \(n == 1 ? "1 notice" : "\(n) notices"). They send when Orca opens."
        case .sent(let at, let kind, let ref): "Sent \(when(at)): \(kind.words) \(ref)"
        case .failed(_, let kind, let ref, let error, let tries):
            "Not sent: \(kind.words) \(ref). \(Self.firstLine(error)) Try \(tries) of \(Events.maxTries)"
                + (tries >= Events.maxTries ? ", no more tries." : ".")
        case .test(let at, nil): "Test sent \(when(at))."
        case .test(_, let error?): "Test not sent: \(Self.firstLine(error))"
        }
    }
}

extension Events {
    /// The failed notices for Last Call, newest first, less the dismissed ones (ids).
    public static func failed(_ notices: [EventNotice], dismissed: Set<String>) -> [EventNotice] {
        notices.filter { $0.failed && !dismissed.contains($0.id) }.sorted { $0.at > $1.at }
    }

    /// The dismissed ids that still name a failed notice; the others go, so the stored list does not grow.
    public static func keptDismissals(_ dismissed: Set<String>, notices: [EventNotice]) -> Set<String> {
        dismissed.intersection(notices.filter(\.failed).map(\.id))
    }

    /// The notices of the PRs that route `index` takes: the first route that matches each PR is that route. No route
    /// takes a review: the reviewer of Auto Approve does.
    public static func notices(of index: Int, routes: [EventRoute], _ notices: [EventNotice]) -> [EventNotice] {
        notices.filter { n in n.payload.kind != .review && routes.firstIndex { $0.matches(repo: n.payload.repo, base: n.payload.base) } == index }
    }

    public static func status(of index: Int, routes: [EventRoute], notices all: [EventNotice], orcaWaits: Bool,
                              test: RouteStatus? = nil) -> RouteStatus {
        let route = routes[index]
        guard route.enabled else { return .off(owner: route.name) }
        return status(of: notices(of: index, routes: routes, all), orcaWaits: orcaWaits, test: test)
    }

    /// The status of the notices of one row. First, while `orcaWaits`, the notices that wait; then the newer of the
    /// newest failed try and the newest send. A test (Send Test, this session) shows when it is newer.
    public static func status(of mine: [EventNotice], orcaWaits: Bool, test: RouteStatus? = nil) -> RouteStatus {
        let waiting = mine.filter { $0.sentAt == nil && $0.tries < Events.maxTries }
        if orcaWaits, !waiting.isEmpty { return .waiting(count: waiting.count) }
        func ref(_ n: EventNotice) -> String { "\(n.repo)#\(n.number)" }
        let failed: RouteStatus? = mine.filter { $0.sentAt == nil && $0.tries > 0 }.max { $0.at < $1.at }
            .map { .failed(at: $0.at, kind: $0.payload.kind, ref: ref($0), error: $0.error ?? "", tries: $0.tries) }
        let sent: RouteStatus? = mine.filter { $0.sentAt != nil }.max { $0.sentAt! < $1.sentAt! }
            .map { .sent(at: $0.sentAt!, kind: $0.payload.kind, ref: ref($0)) }
        let stored = [failed, sent].compactMap { $0 }.max { $0.at! < $1.at! } ?? .none
        guard let test, let testAt = test.at else { return stored }
        return (stored.at.map { testAt >= $0 } ?? true) ? test : stored
    }
}

extension RouteStatus {
    var at: Date? {
        switch self {
        case .sent(let at, _, _), .failed(let at, _, _, _, _), .test(let at, _): at
        case .none, .off, .waiting: nil
        }
    }
}

extension EventNotice {
    public var lastCallTitle: String { "Bot not told: \(repo)#\(number) \(payload.kind.words)" }
    public var lastCallDetail: String {
        "\(payload.recipient): \(RouteStatus.firstLine(error ?? "")) \(tries) of \(Events.maxTries) tries."
    }
}

extension EventPayload {
    /// The payload of Send Test, with no PR.
    public static func test(_ route: EventRoute, at: Date) -> EventPayload {
        let owner = String(route.repo.split(separator: "/").first ?? "")
        return EventPayload(kind: .test, recipient: route.recipient, repo: route.repo, number: 0, title: "Test notice from Rounds",
                            url: URL(string: "https://github.com/\(owner)")!, base: route.base ?? "", headBranch: nil,
                            headSHA: "", mergeCommitSHA: nil, mergeMethod: "", author: nil, approvers: [], reasons: [],
                            error: nil, ticket: nil, at: at.formatted(Date.ISO8601FormatStyle()))
    }
}
