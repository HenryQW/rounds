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

    /// The name of the server, the same in any case and with the default port or none.
    public var server: String {
        guard var server = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        if server.port == (server.scheme == "https" ? 443 : 80) { server.port = nil }
        return (server.string ?? url.absoluteString).lowercased()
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

/// The only requests Rounds makes to magpie. The key goes only to this address.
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

    /// With `kept=1`, magpie answers from its last reading and asks no AI provider.
    public var quotas: URLRequest { request("quotas?kept=1&holds=0") }
    public var accounts: URLRequest { request("accounts") }
    /// magpie answers with its last reading, then asks the AI providers for each value older than one minute.
    public var plainQuotas: URLRequest { request("quotas", timeout: 20) }

    /// magpie asks the AI providers, then answers.
    public func refresh(provider: String? = nil, user: String? = nil) -> URLRequest {
        let query = [("provider", provider), ("user", user)].compactMap { name, value in
            // Each other character is encoded: a server can read "+" as a space.
            value?.addingPercentEncoding(withAllowedCharacters: Self.unreserved).map { "\(name)=\($0)" }
        }
        var request = request((["quotas/refresh"] + (query.isEmpty ? [] : [query.joined(separator: "&")])).joined(separator: "?"), timeout: 35)
        request.httpMethod = "POST"
        return request
    }

    /// Tells a read-only key from another key, and does no work in magpie: magpie refuses a read-only key each path that is
    /// not on its list, and for another key it has nothing at this path for a GET.
    public var kind: URLRequest { request("quotas/refresh") }

    /// nil: another answer, which does not tell the kind of the key.
    public static func isReadOnly(status: Int, body: Data) -> Bool? {
        switch status {
        case 403:
            let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
            return error?["code"] as? String == "gateway_key_read_only" ? true : nil
        case 404, 405: return false
        default: return nil
        }
    }

    /// Of RFC 3986, so ASCII only.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func request(_ path: String, timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(address.url.absoluteString)/v1/magpie/\(path)")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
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
            reading = .text(text(window["balanceText"]).map(minusFirst) ?? [amount, text(window["unit"])].compactMap(\.self).joined(separator: " "), amount: balance)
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
        reading = .text(minusFirst(balance), amount: amount)
        (resetsAt, notRead, hasCredits) = (nil, false, false)
        self.stopsAccount = stopsAccount
    }
}

/// The state of an account, from the first rule of `QuotaAccount.state` that holds. It is `unread` only when no
/// deciding limit has a reading.
public enum QuotaState: Sendable, Equatable { case off, signedOut, failed, noValue, empty, low, available, unread }

public struct QuotaAccount: Sendable, Equatable, Identifiable, CustomReflectable {
    public let id: String
    /// magpie's fixed ID of the account; nil when magpie leaves it out, for example for an account of a remote magpie.
    public let pin: String?
    /// magpie's id of the provider, such as "claude".
    public let service: String
    public let serviceTitle: String
    public let name: String
    /// As magpie has it, spaces too: a refresh sends it back. It can be an email.
    public let user: String?
    public let plan: String?
    /// In magpie's order.
    public let limits: [QuotaLimit]
    /// When magpie read the limits.
    public let readAt: Date?
    /// The last good read: only the `readAt` of magpie, so a refresh can compare it.
    public let lastRead: Date?
    /// Whether magpie may send requests to the account.
    public let isOn: Bool
    let signInEnds: Date?
    /// Why the last read of magpie failed. Its own words can hold an email, so they are not kept.
    let problem: Problem?

    enum Problem { case signedOut, failed }

    /// For a print, a dump and a failed test: the user is not in it.
    public var customMirror: Mirror { Mirror(self, children: ["id": id, "lastRead": lastRead as Any, "isOn": isOn]) }

    /// Not by the `id`: it can hold a position.
    public func isSame(as other: QuotaAccount) -> Bool {
        (service, pin, user, name) == (other.service, other.pin, other.user, other.name)
    }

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

/// The accounts of one service, as one table.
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

/// The accounts that a key sees, from its answer of `accounts`.
public struct QuotaScope: Sendable {
    private let pins: Set<String>
    private let users: Set<[String]>

    /// Throws when the body is not a list.
    public init(accounts: Data) throws {
        let items = try QuotaReply.items(accounts)
        pins = Set(items.compactMap { text($0["pin"]) })
        users = Set(items.compactMap { item in text(item["provider"]).map { Self.user($0, item["user"]) } })
    }

    public func contains(_ account: QuotaAccount) -> Bool {
        account.pin.map(pins.contains) ?? users.contains(Self.user(account.service, account.user))
    }

    private static func user(_ provider: String, _ user: Any?) -> [String] { [provider, text(user) ?? ""].map { $0.lowercased() } }
}

/// Best first: the order of the cases counts.
public enum QuotaResult: Sendable, Comparable {
    case updated
    /// magpie read it less than one minute before the click, so it did not ask again.
    case justUpdated
    /// Off in magpie, so magpie can leave it out.
    case notAsked
    case notUpdated
}

public struct QuotaRefreshed: Sendable, Equatable {
    /// From the answer after the refresh, or the asked one when that answer does not have it.
    public let account: QuotaAccount
    public let result: QuotaResult

    public init(account: QuotaAccount, result: QuotaResult) { (self.account, self.result) = (account, result) }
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
                // Not the user of the account item beside a card: the card can be of another account.
                user: (quota.isEmpty ? listed : quota)["user"].flatMap { text($0) == nil ? nil : $0 as? String },
                plan: text(quota["plan"]) ?? text(listed["plan"]), limits: limits,
                readAt: date(quota["readAt"]) ?? date(quota["asOf"]), lastRead: date(quota["readAt"]), isOn: listed["on"] as? Bool ?? true,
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

    /// A refresh names an account to magpie only by its provider and user.
    public func canName(_ account: QuotaAccount) -> Bool {
        let accounts = accounts.filter { $0.service == account.service }
        guard accounts.count > 1 else { return true }
        guard let user = account.user?.lowercased() else { return false }
        return accounts.count { $0.user?.lowercased() == user } == 1
    }

    /// `before`: the answer just before the refresh. When more accounts match one, the worst counts.
    public func results(of asked: [QuotaAccount], since before: QuotaReply, clicked: Date) -> [QuotaRefreshed] {
        asked.map { account in
            let old = before.accounts.filter(account.isSame), new = accounts.filter(account.isSame)
            let recent = clicked.addingTimeInterval(-60)
            // With no time before, a time of long ago is not a new read.
            let last = old.compactMap(\.lastRead).max() ?? recent
            let results = new.map { new -> QuotaResult in
                if new.problem != nil { return .notUpdated }
                if let read = new.lastRead, read > last { return .updated }
                if let read = new.lastRead, read > recent { return .justUpdated }
                return new.isOn ? .notUpdated : .notAsked
            }
            return QuotaRefreshed(account: new.max { ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast) } ?? account,
                                  result: new.count < old.count ? .notUpdated : results.max() ?? .notUpdated)
        }
    }

    fileprivate static func items(_ body: Data) throws -> [[String: Any]] {
        guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any], let data = object["data"] as? [Any] else {
            throw InvalidBody()
        }
        return data.compactMap { $0 as? [String: Any] }
    }
}

/// magpie writes "$-2.76", also with a currency code, and "≈$-2.76" for an estimate.
private func minusFirst(_ amount: String) -> String {
    guard let match = amount.firstMatch(of: /^(≈?)([A-Z]{0,3}\p{Sc}|[A-Z]{3})-(?=[\d.])/) else { return amount }
    let currency = String(match.2)
    // Not each word of three letters: "GPT-5".
    guard currency.last?.isLetter == false || Locale.commonISOCurrencyCodes.contains(currency) else { return amount }
    return match.1 + "-" + currency + amount[match.range.upperBound...]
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
