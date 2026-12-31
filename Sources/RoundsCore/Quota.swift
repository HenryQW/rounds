import Foundation

/// `text` is the sentence to show the user.
public struct MagpieInputError: Error, Equatable {
    public let text: String
}

/// The base URL of a magpie gateway: scheme, host and port only.
public struct MagpieAddress: Sendable, Equatable {
    public let url: URL

    public init(_ text: String) throws(MagpieInputError) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let typed = URLComponents(string: text.contains("://") ? text : "http://" + text, encodingInvalidCharacters: false),
              let scheme = typed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = typed.host, !host.isEmpty, (1...65535).contains(typed.port ?? 80),
              ["", "/"].contains(typed.path), typed.user == nil, typed.password == nil, typed.query == nil, typed.fragment == nil
        else { throw MagpieInputError(text: "Enter only a server and a port, for example https://magpie.example.") }
        guard scheme == "https" || Self.allowsHTTP(host) else {
            throw MagpieInputError(text: "Use https for this address. http works only for localhost, a private network address or a Tailscale address (100.64.0.0/10).")
        }
        var base = URLComponents()
        (base.scheme, base.encodedHost, base.port) = (scheme, typed.encodedHost, typed.port)
        guard let url = base.url else { throw MagpieInputError(text: "Enter only a server and a port, for example https://magpie.example.") }
        self.url = url
    }

    /// The hosts that macOS lets the app reach with http. Resources/Info.plist has the exception for 100.64.0.0/10.
    private static func allowsHTTP(_ host: String) -> Bool {
        if host.lowercased() == "localhost" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { part in UInt8(part).flatMap { String($0) == part ? $0 : nil } }
        guard parts.count == 4, bytes.count == 4 else { return false }
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _), (172, 16...31), (192, 168), (100, 64...127): return true
        default: return false
        }
    }
}

/// The only two requests Rounds makes to magpie.
public struct MagpieConnection: Sendable, Equatable {
    public let address: MagpieAddress
    public let key: String

    public init(address: MagpieAddress, key: String) throws(MagpieInputError) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw MagpieInputError(text: "Enter the API key of magpie.") }
        guard !key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else {
            throw MagpieInputError(text: "The API key cannot contain spaces or line breaks.")
        }
        self.address = address
        self.key = key
    }

    /// Always with `kept=1`: magpie answers from its last reading. Without it, magpie asks each AI provider.
    public var quotas: URLRequest { request("quotas?kept=1&holds=0") }
    public var accounts: URLRequest { request("accounts") }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(address.url.absoluteString)/v1/magpie/\(path)")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }
}

public enum QuotaValue: Sendable, Equatable {
    /// The percent left, 0...100.
    case percent(Double)
    /// Words of magpie; `amount` is what is left when the words tell a balance.
    case text(String, amount: Double?)
    case unlimited
}

/// Worst first, so the `min` of the deciding limits gives the state of the account.
public enum QuotaLevel: Sendable, Comparable { case empty, low, available }

/// One allowance of an account, such as "5 hours" or "7 days".
public struct QuotaLimit: Sendable, Equatable {
    public let name: String
    public let resetsAt: Date?
    /// Whether magpie gives `notReadSince`: it has not read this limit since its reset.
    private let notRead: Bool
    /// Whether the account stops when this limit is used up (a deciding limit).
    public let stopsAccount: Bool
    /// At 0 left, the account goes on with credits it holds.
    let hasCredits: Bool
    private let reading: QuotaValue

    /// The limit started again after its last reading, so what it has left is not known.
    public func isUnread(_ now: Date) -> Bool { notRead || resetsAt.map { $0 <= now } ?? false }

    /// nil while the limit is unread: magpie then says 100% left, which is not a reading.
    public func value(_ now: Date) -> QuotaValue? { isUnread(now) ? nil : reading }

    public func level(_ now: Date) -> QuotaLevel? {
        switch value(now) {
        case nil: nil
        case .percent(let left) where left <= 0, .text(_, .some(let left)) where left <= 0: hasCredits ? .low : .empty
        case .percent(let left) where left < 20: .low
        default: .available
        }
    }

    /// One item of `windows`; nil when its name or its value is missing.
    init?(window: Any) {
        guard let window = window as? [String: Any], let name = text(window["name"]) else { return nil }
        let flag = { (key: String) in window[key] as? Bool ?? false }
        if flag("text") {
            reading = .text(window["display"] as? String ?? "", amount: nil)
        } else if let balance = window["balance"] as? Double {
            let amount = balance.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))
            reading = .text(text(window["balanceText"]) ?? [amount, text(window["unit"])].compactMap(\.self).joined(separator: " "), amount: balance)
        } else if flag("unlimited") {
            reading = .unlimited
        } else if let left = window["remaining"] as? Double, left.isFinite {
            reading = .percent(min(max(left, 0), 100))
        } else {
            return nil
        }
        self.name = name.replacing(" · ", with: " ")
        resetsAt = date(window["resetsAt"])
        // Also when it is not a date: the 100% beside it is not a reading.
        notRead = window["notReadSince"].map { !($0 is NSNull) } ?? false
        hasCredits = flag("credits")
        // " · " in a name marks a limit of one model only.
        stopsAccount = !(flag("aside") || flag("unlimited") || flag("text") || text(window["lane"]) != nil || name.contains(" · "))
    }

    /// The balance of a whole account, in magpie's words ("$12.40").
    init(balance: String, stopsAccount: Bool) {
        let number = balance.firstMatch(of: /(-\s*[^\d\s]?\s*)?(\d[\d,]*(?:\.\d+)?)/)
        let amount = number.flatMap { Double($0.2.replacing(",", with: "")) }.map { number?.1 == nil ? $0 : -$0 }
        name = "Balance"
        reading = .text(balance, amount: amount)
        (resetsAt, notRead, hasCredits) = (nil, false, false)
        self.stopsAccount = stopsAccount
    }
}

/// The state of an account, from the first rule of `QuotaAccount.state` that holds. It is `unread` only when no
/// deciding limit has a reading.
public enum QuotaState: Sendable, Equatable { case off, signedOut, failed, noValue, empty, low, available, unread }

public struct QuotaAccount: Sendable, Equatable, Identifiable {
    public let id: String
    /// magpie's fixed ID of the account; nil when magpie leaves it out, for example for an account of a remote magpie.
    public let pin: String?
    /// magpie's id of the provider, such as "claude".
    public let service: String
    public let serviceTitle: String
    public let name: String
    public let plan: String?
    /// In magpie's order.
    public let limits: [QuotaLimit]
    /// When magpie read the limits.
    public let readAt: Date?
    /// Whether magpie may send requests to the account.
    public let isOn: Bool
    let signInEnds: Date?
    /// Why the last read of magpie failed. Its own words can hold an email, so they are not kept.
    let problem: Problem?

    enum Problem { case signedOut, failed }

    public func state(_ now: Date) -> QuotaState {
        if !isOn { return .off }
        if problem == .signedOut || signInEnds.map({ $0 <= now }) ?? false { return .signedOut }
        if problem == .failed { return .failed }
        if limits.isEmpty { return .noValue }
        let deciding = limits.filter(\.stopsAccount)
        if deciding.isEmpty { return .available }
        return switch deciding.compactMap({ $0.level(now) }).min() {
        case .empty: .empty
        case .low: .low
        case .available: .available
        case nil: .unread
        }
    }
}

/// The accounts of one service, as one table. It knows the accounts that the user hid.
public struct QuotaSection: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// By name, the hidden ones too.
    public let accounts: [QuotaAccount]
    public let hidden: Set<QuotaAccount.ID>
    /// The limit names of the accounts that are not hidden, each one time, in the order that magpie gives them.
    public let columns: [String]

    public var shown: [QuotaAccount] { accounts.filter { !hidden.contains($0.id) } }
}

/// Both answers of magpie, as accounts.
public struct QuotaReply: Sendable, Equatable {
    public struct InvalidBody: Error {}

    /// The services that come first, with their titles.
    private static let known = [("claude", "Claude"), ("codex", "Codex"), ("copilot", "Copilot"), ("grok", "Grok")]

    public let accounts: [QuotaAccount]

    /// Skips an item with no provider, and throws only when a body is not a list.
    public init(quotas: Data, accounts: Data) throws {
        let listed = try Self.items(accounts)
        var matched: Set<Int> = []
        var ids: Set<String> = []
        var result: [QuotaAccount] = []

        func add(_ service: String, quota: [String: Any], listed: [String: Any]) {
            let title = Self.known.first { $0.0 == service }?.1 ?? text(quota["name"]) ?? text(listed["providerName"]) ?? service
            let windows = quota["windows"] as? [Any] ?? []
            var limits = windows.compactMap(QuotaLimit.init(window:))
            if let balance = text(quota["balance"]) {
                // Beside windows, the balance of a subscription is only extra credits.
                limits.append(QuotaLimit(balance: balance, stopsAccount: quota["kind"] as? String == "balance" || windows.isEmpty))
            }
            let readError = text(quota["readError"]).flatMap { $0.hasPrefix("still being read") ? nil : $0 }
            let errors = [text(quota["error"]), readError].compactMap(\.self)
            let signedOut = errors.contains { $0.contains(/signed out|sign[ -]in|log ?in/.ignoresCase()) }
            let id = text(quota["pin"]) ?? text(listed["pin"]) ?? service
            result.append(QuotaAccount(
                id: ids.insert(id).inserted ? id : "\(id)#\(result.count)",
                // Not the pin of an account that only has the same user: another row can have that pin.
                pin: text((quota.isEmpty ? listed : quota)["pin"]), service: service, serviceTitle: title,
                name: text(quota["alias"]) ?? text(listed["label"]) ?? text(quota["user"]) ?? text(quota["seat"]) ?? title,
                plan: text(quota["plan"]) ?? text(listed["plan"]), limits: limits,
                readAt: date(quota["readAt"]) ?? date(quota["asOf"]), isOn: listed["on"] as? Bool ?? true,
                signInEnds: date(quota["signInEnds"]), problem: signedOut ? .signedOut : errors.isEmpty ? nil : .failed))
        }

        for quota in try Self.items(quotas) {
            guard let service = text(quota["provider"]) else { continue }
            let index = text(quota["pin"]).flatMap { pin in listed.firstIndex { text($0["pin"]) == pin } }
                ?? text(quota["user"]).flatMap { user in listed.firstIndex { text($0["provider"]) == service && text($0["user"]) == user } }
            if let index { matched.insert(index) }
            add(service, quota: quota, listed: index.map { listed[$0] } ?? [:])
        }
        // A key with no quota has no allowance to show.
        for (index, item) in listed.enumerated() where !matched.contains(index) && item["kind"] as? String == "account" {
            if let service = text(item["provider"]) { add(service, quota: [:], listed: item) }
        }
        self.accounts = result
    }

    public func sections(hidden: Set<QuotaAccount.ID> = []) -> [QuotaSection] {
        let order = Self.known.map(\.0)
        return Dictionary(grouping: accounts, by: \.service).map { service, accounts in
            let sorted = accounts.sorted { before(($0.name, $0.id), ($1.name, $1.id)) }
            var columns: [String] = []
            for names in sorted.filter({ !hidden.contains($0.id) }).map({ $0.limits.map(\.name) }) {
                for (i, name) in names.enumerated() where !columns.contains(name) {
                    // An account can lack a limit that the others have first.
                    columns.insert(name, at: names[i...].lazy.compactMap(columns.firstIndex).first ?? columns.count)
                }
            }
            return QuotaSection(id: service, title: accounts[0].serviceTitle, accounts: sorted,
                                hidden: hidden.intersection(sorted.map(\.id)), columns: columns)
        }.sorted { a, b in
            let (i, j) = (order.firstIndex(of: a.id) ?? order.count, order.firstIndex(of: b.id) ?? order.count)
            return i == j ? before((a.title, a.id), (b.title, b.id)) : i < j
        }
    }

    private static func items(_ body: Data) throws -> [[String: Any]] {
        guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any], let data = object["data"] as? [Any] else {
            throw InvalidBody()
        }
        return data.compactMap { $0 as? [String: Any] }
    }
}

/// The id breaks a tie, so equal texts keep one order.
private func before(_ a: (text: String, id: String), _ b: (text: String, id: String)) -> Bool {
    let order = a.text.localizedStandardCompare(b.text)
    return order == .orderedSame ? a.id < b.id : order == .orderedAscending
}

private func text(_ value: Any?) -> String? {
    let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? nil : text
}

private func date(_ value: Any?) -> Date? { (value as? String).flatMap { try? internetDate($0) } }
