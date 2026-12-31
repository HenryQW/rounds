import CryptoKit
import Foundation
import Observation
import RoundsCore

enum RefreshTarget: Equatable {
    case all
    case service(String)
    case account(QuotaAccount)

    func accounts(in reply: QuotaReply) -> [QuotaAccount] {
        switch self {
        case .all: reply.accounts
        case .service(let id): reply.accounts.filter { $0.service == id }
        case .account(let account): reply.accounts.filter(account.isSame)
        }
    }
}

enum RefreshOff { case noKey, cannotName }

struct QuotaOutcome: Equatable {
    let target: RefreshTarget
    let time: Date
    /// Sentences of Rounds for what failed.
    var failures: [String] = []
    /// Empty when the answer after the refresh is not known.
    var results: [QuotaRefreshed] = []
    /// No account went through the refresh key, so magpie reads again only after a minute.
    var isPlain = false

    private var behind: [QuotaRefreshed] { results.filter { $0.result >= .notAsked } }

    func mark(_ account: QuotaAccount) -> QuotaResult? {
        guard let done = results.first(where: { $0.account.isSame(as: account) }), !Self.isNewer(account, than: done) else { return nil }
        if case .account = target, done.result == .justUpdated, failures.isEmpty { return .justUpdated }
        return done.result >= .notAsked ? done.result : nil
    }

    /// What is still true after a good read; nil when nothing is left to say.
    func current(_ reply: QuotaReply, now: Date) -> QuotaOutcome? {
        let isOld = now.timeIntervalSince(time) > 60
        var new = self
        if isOld { new.failures = [] }
        // Also an account that magpie does not have any more.
        new.results.removeAll { done in
            done.result >= .notAsked && reply.accounts.filter(done.account.isSame).allSatisfy { Self.isNewer($0, than: done) }
        }
        return new.failures.isEmpty && (new.results.isEmpty || isOld && new.behind.isEmpty) ? nil : new
    }

    private static func isNewer(_ account: QuotaAccount, than done: QuotaRefreshed) -> Bool {
        account.lastRead.map { $0 > done.account.lastRead ?? .distantPast } ?? false
    }
}

/// What each AI account of a magpie gateway has left (spec 2.12). The keys live only in the Keychain, the replies only
/// in memory. The log names the status code of a refused request, and nothing else of it.
@MainActor @Observable
final class QuotaStore {
    static let shared = QuotaStore()

    enum Problem: Error { case noAnswer, timeout, blocked, keyRefused, badReply, keychain
        case refreshKeyRefused, refreshKeyLimited
    }

    /// `testing`: nothing is saved yet, so a cancel can stop it.
    enum Change { case testing, saving }

    /// `unknown`: not read yet, or the Keychain did not give it.
    enum RefreshKey { case unknown, none, set }

    /// Runs on `keychainIO`; tests replace it.
    struct KeyStore: Sendable {
        var read: @Sendable (KeychainItem) throws -> String? = { try $0.read().flatMap { String(data: $0, encoding: .utf8) } }
        var save: @Sendable (KeychainItem, String) throws -> Void = { try $0.save(Data($1.utf8)) }
        var delete: @Sendable (KeychainItem) throws -> Void = { try $0.delete() }
    }

    private static let addressKey = "magpieAddress", hiddenKey = "magpieHidden"
    static let unsaved = "Could not save the magpie key to Keychain."
    static let unremoved = "Could not remove the magpie key from Keychain."
    static let unsavedRefresh = "Could not save the refresh key to Keychain."
    static let unremovedRefresh = "Could not remove the refresh key from Keychain."
    static let unreadRefresh = "Could not read the refresh key from Keychain. Try again, or set a new one in Connection."

    /// nil while Rounds is not connected to magpie.
    private(set) var address: MagpieAddress?
    /// A failed read keeps the last good reply and its time.
    private(set) var reply: QuotaReply?
    private(set) var readAt: Date?
    private(set) var problem: Problem?
    /// The time for the states and ages.
    private(set) var now = Date()
    private(set) var change: Change?
    var isChanging: Bool { change != nil }
    private(set) var refreshKey = RefreshKey.unknown
    private(set) var refreshing: RefreshTarget?
    private(set) var outcome: QuotaOutcome?
    /// `MagpieAddress.hiddenKey` of each hidden account, also of another magpie and of an account that magpie does not send now.
    private var hiddenKeys: [String]

    /// nil until the key is read.
    @ObservationIgnored private var connection: MagpieConnection?
    @ObservationIgnored private var refresher: MagpieConnection?
    /// A new value with each connect and disconnect: the results of an older one are dropped.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var reading: (revision: Int, task: Task<Void, Never>)?
    @ObservationIgnored private let keys: KeyStore
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let pause: @Sendable (Duration) async -> Void
    @ObservationIgnored private let defaults: UserDefaults

    init(keys: KeyStore = KeyStore(), defaults: UserDefaults = appDefaults,
         fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await OutboundSession.noRedirects.data(for: $0) },
         pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.keys = keys
        self.defaults = defaults
        self.pause = pause
        self.fetch = fetch
        address = defaults.string(forKey: Self.addressKey).flatMap { try? MagpieAddress($0) }
        hiddenKeys = defaults.stringArray(forKey: Self.hiddenKey) ?? []
    }

    /// The accounts of the last reply that the user hid on this Mac.
    var hidden: Set<QuotaAccount.ID> {
        guard let reply, !hiddenKeys.isEmpty else { return [] }
        return Set(reply.accounts.filter(isHidden).map(\.id))
    }

    func isHidden(_ account: QuotaAccount) -> Bool {
        guard let address, let pin = account.pin else { return false }
        return hiddenKeys.contains(address.hiddenKey(pin: pin))
    }

    /// Does nothing for an account with no pin: its id can go to another account.
    func setHidden(_ account: QuotaAccount, _ hidden: Bool) {
        guard let key = account.pin.flatMap({ address?.hiddenKey(pin: $0) }) else { return }
        hiddenKeys.removeAll { $0 == key }
        if hidden { hiddenKeys.append(key) }
        defaults.set(hiddenKeys, forKey: Self.hiddenKey)
    }

    /// An empty key keeps the saved one, only for the same server. The caller reads. Returns the sentence for the user on failure.
    func connect(address text: String, key: String, refreshKey: String) async -> String? {
        var address: MagpieAddress, new: MagpieConnection?, newRefresh: MagpieConnection?
        let isTyped = { (key: String) in !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let isSame: Bool
        do throws(MagpieInputError) {
            address = try MagpieAddress(text)
            isSame = address.server == self.address?.server
            if isSame, let saved = self.address { address = saved }
            guard isSame || isTyped(key) else { return "Enter the read-only key." }
            new = isTyped(key) ? try MagpieConnection(address: address, key: key) : nil
            newRefresh = isTyped(refreshKey) ? try MagpieConnection(address: address, key: refreshKey) : nil
        } catch { return error.text }
        guard !Demo.isOn, !isChanging, new != nil || newRefresh != nil else { return nil }
        change = .testing
        defer { change = nil }
        if let problem = await test(new, newRefresh) { return problem }
        guard !Task.isCancelled else { return nil }
        change = .saving
        drop()
        if isSame {
            if let new {
                guard await onKeychain({ [keys] in try keys.save(.magpieKey, new.key) }) != nil else { return Self.unsaved }
                connection = new
            }
            if let newRefresh { return await saveRefresh(newRefresh) }
            return nil
        }
        guard let new else { return nil }
        // The old address goes first: after a crash, the new key then has no address to go to.
        let old = defaults.string(forKey: Self.addressKey)
        defaults.removeObject(forKey: Self.addressKey)
        defaults.synchronize()
        guard await onKeychain({ [keys] in try keys.save(.magpieKey, new.key) }) != nil else {
            defaults.set(old, forKey: Self.addressKey)
            return Self.unsaved
        }
        defaults.set(new.address.url.absoluteString, forKey: Self.addressKey)
        use(new)
        if let newRefresh { return await saveRefresh(newRefresh) }
        return await onKeychain { [keys] in try keys.delete(.magpieRefreshKey) } == nil ? Self.unremovedRefresh : nil
    }

    /// magpie says which key can only read. A comparison with a saved key cannot tell which of the two is in the wrong field.
    private func test(_ new: MagpieConnection?, _ newRefresh: MagpieConnection?) async -> String? {
        if new == nil, connection == nil { await readKeys() }
        // A refresh needs the read-only key too.
        if new == nil, connection == nil { return Problem.keychain.words.what }
        var areReadOnly: [Bool?] = []
        for (typed, isRefresh) in [(new, false), (newRefresh, true)] {
            guard let typed, !Task.isCancelled else { areReadOnly.append(nil); continue }
            do {
                _ = try await answer(typed.accounts, withRefreshKey: isRefresh)
                areReadOnly.append(try await isReadOnly(typed, withRefreshKey: isRefresh))
            } catch { return "\(isRefresh ? "Refresh key" : "Read-only key"): \(error.words.what)" }
        }
        // Else a refresh key could go out with each read.
        return switch (areReadOnly[0], areReadOnly[1]) {
        case (false?, true?): "The keys are in the wrong fields. Paste each key in the other field."
        case (false?, _): "The read-only key can do more than read. Paste a key that can only read."
        case (_, true?): "The refresh key can only read. Paste a key with full access."
        default: nil
        }
    }

    private func saveRefresh(_ new: MagpieConnection) async -> String? {
        let item = "\(new.address.url.absoluteString)\n\(new.key)"
        guard await onKeychain({ [keys] in try keys.save(.magpieRefreshKey, item) }) != nil else { return Self.unsavedRefresh }
        (refresher, refreshKey) = (new, .set)
        return nil
    }

    /// Returns the sentence for the user when a key stays in the Keychain; Rounds is still connected then.
    func disconnect() async -> String? {
        guard !Demo.isOn, !isChanging, address != nil else { return nil }
        change = .saving
        defer { change = nil }
        drop()
        guard await onKeychain({ [keys] in try keys.delete(.magpieRefreshKey) }) != nil else { return Self.unremovedRefresh }
        (refresher, refreshKey) = (nil, .none)
        guard await onKeychain({ [keys] in try keys.delete(.magpieKey) }) != nil else { return Self.unremoved }
        defaults.removeObject(forKey: Self.addressKey)
        use(nil)
        return nil
    }

    /// A read or a refresh that runs then sends nothing more.
    private func drop() {
        revision += 1
        (refreshing, outcome) = (nil, nil)
    }

    /// After a Keychain failure only a new call of `read` or `poll` tries again, so a refused Keychain prompt does
    /// not come back each minute.
    func poll() async {
        now = Date()
        await read()
        while (try? await Task.sleep(for: .seconds(60))) != nil {
            now = Date()
            if problem != .keychain { await read() }
        }
    }

    /// Asks no AI provider. Does nothing while a refresh runs: an older answer could replace a newer one.
    func read() async {
        guard !Demo.isOn, address != nil, !isChanging, refreshing == nil, reading?.revision != revision else { return }
        let revision = revision
        // In a task of its own: a page that goes during a read must not drop it, because the next page skips its read then.
        let task = Task {
            do throws(Problem) {
                if let new = try await lastReading(revision) {
                    show(new)
                    readAt = now
                    outcome = outcome?.current(new, now: now)
                }
            } catch { if revision == self.revision { (problem, now) = (error, Date()) } }
            if reading?.revision == revision { reading = nil }
        }
        reading = (revision, task)
        await task.value
    }

    func refreshOff(_ target: RefreshTarget) -> RefreshOff? {
        if refreshKey == .none { return .noKey }
        if case .account(let account) = target, reply?.canName(account) == false { return .cannotName }
        return nil
    }

    func canRefresh(_ target: RefreshTarget) -> Bool {
        !isChanging && refreshing == nil && reply?.accounts.isEmpty == false && refreshOff(target) == nil
    }

    /// Only for an action of the user, and nothing repeats it: magpie asks the AI providers again.
    @discardableResult func refresh(_ target: RefreshTarget) -> Task<Void, Never>? {
        guard !Demo.isOn, canRefresh(target), let asked = reply.map(target.accounts), !asked.isEmpty else { return nil }
        let clicked = Date(), revision = revision
        (refreshing, outcome) = (target, nil)
        return Task {
            let outcome = await ask(target, asked, clicked, revision)
            guard revision == self.revision else { return }
            now = Date()
            if outcome?.results.isEmpty == false { readAt = now }
            (refreshing, self.outcome) = (nil, outcome)
        }
    }

    private func ask(_ target: RefreshTarget, _ wanted: [QuotaAccount], _ clicked: Date, _ revision: Int) async -> QuotaOutcome? {
        func failed(_ failures: [String]) -> QuotaOutcome { QuotaOutcome(target: target, time: Date(), failures: failures) }
        await reading?.task.value
        guard revision == self.revision else { return nil }
        if refresher == nil { await readKeys() }
        guard revision == self.revision else { return nil }
        guard let refresher else { return failed([refreshKey == .none ? RefreshOff.noKey.words : Self.unreadRefresh]) }

        let before: QuotaReply, scope: QuotaScope
        do {
            guard let reply = try await lastReading(revision) else { return nil }
            before = reply
            show(before)
            scope = try await answer(refresher.accounts, withRefreshKey: true)
        } catch { return failed([error.sentence]) }
        guard revision == self.revision else { return nil }
        let asked = target.accounts(in: before)
        guard let first = asked.first else {
            return QuotaOutcome(target: target, time: Date(), results: wanted.map { QuotaRefreshed(account: $0, result: .notUpdated) })
        }
        let request: URLRequest
        switch target {
        case .all: request = refresher.refresh()
        case .service(let id): request = refresher.refresh(provider: id)
        case .account:
            guard before.canName(first) else { return failed([RefreshOff.cannotName.words]) }
            request = refresher.refresh(provider: first.service, user: first.user)
        }

        // magpie can have read some accounts also when a request fails, so a failure does not stop the next steps.
        var failures: [String] = []
        func add(_ problem: Problem) { if !failures.contains(problem.sentence) { failures.append(problem.sentence) } }
        let outside = asked.filter { !scope.contains($0) }
        if outside.count < asked.count {
            do { _ = try await answer(request, withRefreshKey: true) } catch { add(error) }
            guard revision == self.revision else { return nil }
        }
        // magpie asks the AI providers only for a value older than one minute.
        let old = outside.filter { $0.lastRead.map { Date().timeIntervalSince($0) >= 60 } ?? true }
        var isWaiting = false
        if !old.isEmpty, let connection {
            // After the refresh, never together: magpie then does not ask again for what it just read.
            do {
                _ = try await answer(connection.plainQuotas, withRefreshKey: false)
                isWaiting = true
            } catch { add(error) }
            guard revision == self.revision else { return nil }
        }
        let reads = Task { [isWaiting] in
            var last = Result<QuotaReply, Problem>.failure(.timeout)
            while !Task.isCancelled {
                do throws(Problem) {
                    guard let reply = try await lastReading(revision) else { break }
                    show(reply)
                    last = .success(reply)
                    if !isWaiting || reply.results(of: old, since: before, clicked: clicked).allSatisfy({ $0.result == .updated }) { break }
                } catch {
                    // A read that the limit stopped does not undo the good one before it.
                    if !Task.isCancelled { last = .failure(error) }
                    break
                }
                // The plain read does not wait for the AI providers.
                await pause(.seconds(2))
            }
            return last
        }
        // For all reads together, also when each answer is slow.
        let limit = Task {
            await pause(.seconds(15))
            reads.cancel()
        }
        let last = await reads.value
        limit.cancel()
        guard revision == self.revision else { return nil }
        switch last {
        case .success(let after):
            return QuotaOutcome(target: target, time: Date(), failures: failures, results: after.results(of: asked, since: before, clicked: clicked),
                                isPlain: outside.count == asked.count)
        case .failure(let problem):
            add(problem)
            return failed(failures)
        }
    }

    /// Demo mode shows made-up values, and reads neither magpie nor the Keychain.
    func setDemo(address: MagpieAddress, reply: QuotaReply?, readAt: Date?, problem: Problem?, refreshKey: RefreshKey = .set,
                 refreshing: RefreshTarget? = nil, outcome: QuotaOutcome? = nil) {
        (self.address, self.reply, self.readAt, self.problem) = (address, reply, readAt, problem)
        (self.refreshKey, self.refreshing, self.outcome) = (refreshKey, refreshing, outcome)
    }

    private func use(_ new: MagpieConnection?) {
        (connection, address) = (new, new?.address)
        (refresher, refreshKey) = (nil, .none)
        (reply, readAt, problem) = (nil, nil, nil)
    }

    private func show(_ new: QuotaReply) { (reply, problem, now) = (new, nil, Date()) }

    /// The refresh key counts only for the address beside it in its item.
    private func readKeys() async {
        guard let address else { return }
        let revision = revision, needsKey = connection == nil
        let key = needsKey ? await onKeychain { [keys] in try keys.read(.magpieKey) } : nil
        guard revision == self.revision else { return }
        if needsKey {
            connection = key?.flatMap { try? MagpieConnection(address: address, key: $0) }
            // After a refused prompt, no second one.
            if connection == nil { return }
        }
        guard refresher == nil else { return }
        let item = await onKeychain { [keys] in try keys.read(.magpieRefreshKey) }
        guard revision == self.revision else { return }
        guard let item else { return refreshKey = .unknown }
        let parts = item?.split(separator: "\n", maxSplits: 1).map(String.init) ?? []
        refresher = parts.count == 2 && parts[0] == address.url.absoluteString ? try? MagpieConnection(address: address, key: parts[1]) : nil
        refreshKey = refresher == nil ? .none : .set
    }

    private func lastReading(_ revision: Int) async throws(Problem) -> QuotaReply? {
        if connection == nil { await readKeys() }
        guard revision == self.revision else { return nil }
        guard let connection else { throw .keychain }
        async let quotas = body(connection.quotas, withRefreshKey: false)
        async let accounts = body(connection.accounts, withRefreshKey: false)
        let reply: QuotaReply
        do { reply = try await QuotaReply(quotas: quotas, accounts: accounts) } catch { throw error as? Problem ?? .badReply }
        return revision == self.revision ? reply : nil
    }

    /// `refresh`: the request has the refresh key.
    private func answer(_ request: URLRequest, withRefreshKey: Bool) async throws(Problem) -> QuotaScope {
        let body = try await body(request, withRefreshKey: withRefreshKey)
        do { return try QuotaScope(accounts: body) } catch { throw .badReply }
    }

    private func isReadOnly(_ connection: MagpieConnection, withRefreshKey: Bool) async throws(Problem) -> Bool {
        let (body, status) = try await send(connection.kind)
        guard let isReadOnly = MagpieConnection.isReadOnly(status: status, body: body) else { throw problem(status, withRefreshKey: withRefreshKey) }
        return isReadOnly
    }

    private func body(_ request: URLRequest, withRefreshKey: Bool) async throws(Problem) -> Data {
        let (body, status) = try await send(request)
        guard status == 200 else { throw problem(status, withRefreshKey: withRefreshKey) }
        return body
    }

    /// A redirect is not followed, so it is an answer with a status other than 200.
    private func send(_ request: URLRequest) async throws(Problem) -> (Data, status: Int) {
        do {
            let (data, response) = try await fetch(request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw switch (error as? URLError)?.code {
            case .appTransportSecurityRequiresSecureConnection: .blocked
            case .timedOut: .timeout
            default: .noAnswer
            }
        }
    }

    private func problem(_ status: Int, withRefreshKey: Bool) -> Problem {
        log.info("magpie: status \(status)")
        return switch status {
        case 401: withRefreshKey ? .refreshKeyRefused : .keyRefused
        case 403: withRefreshKey ? .refreshKeyLimited : .keyRefused
        default: .badReply
        }
    }

    /// Off the main thread, so a Keychain prompt never blocks the app.
    private func onKeychain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> T? {
        await withCheckedContinuation { done in keychainIO.async { done.resume(returning: try? work()) } }
    }
}

extension MagpieAddress {
    /// A hash, so the settings hold no address and no pin. An address cannot contain the line break. One server gives one key.
    func hiddenKey(pin: String) -> String {
        SHA256.hash(data: Data("\(server)\n\(pin)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
