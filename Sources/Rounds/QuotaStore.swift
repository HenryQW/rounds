import CryptoKit
import Foundation
import Observation
import RoundsCore

/// What a refresh asks magpie to read again.
enum RefreshTarget: Equatable {
    case all
    /// By its id.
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

/// Why a refresh is off.
enum RefreshOff { case noKey, cannotName }

/// How a refresh ended.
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

    /// The result to show at the account, until magpie has a newer reading of it.
    func mark(_ account: QuotaAccount) -> QuotaResult? {
        guard let done = results.first(where: { $0.account.isSame(as: account) }), !Self.isNewer(account, than: done) else { return nil }
        if case .account = target, done.result == .justUpdated { return .justUpdated }
        return done.result >= .notAsked ? done.result : nil
    }

    func isOver(_ reply: QuotaReply, now: Date) -> Bool {
        if failures.isEmpty, behind.isEmpty { return now.timeIntervalSince(time) > 60 }
        return !behind.isEmpty && behind.allSatisfy { done in
            let accounts = reply.accounts.filter(done.account.isSame)
            return !accounts.isEmpty && accounts.allSatisfy { Self.isNewer($0, than: done) }
        }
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
        /// Only of the refresh key.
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
    /// The refresh that runs: one at a time.
    private(set) var refreshing: RefreshTarget?
    /// How the last refresh ended, until its result is old.
    private(set) var outcome: QuotaOutcome?
    /// `MagpieAddress.hiddenKey` of each hidden account, also of another magpie and of an account that magpie does not send now.
    private var hiddenKeys: [String]

    /// nil until the key is read.
    @ObservationIgnored private var connection: MagpieConnection?
    @ObservationIgnored private var refresher: MagpieConnection?
    /// A new value with each connect and disconnect: the results of an older one are dropped.
    @ObservationIgnored private var revision = 0
    /// The read that runs, and its revision.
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

    /// An empty key keeps the saved one, only for the same server. The caller reads. Returns the sentence for the user when
    /// the input is not valid, magpie refuses a key, or a save fails. A cancel of the task stops only the test of the keys.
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
        if let problem = await test(new, newRefresh, isSame: isSame) { return problem }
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

    /// One read with each typed key. Returns the sentence for the first one that is not good.
    private func test(_ new: MagpieConnection?, _ newRefresh: MagpieConnection?, isSame: Bool) async -> String? {
        if new == nil, connection == nil { await readKeys() }
        if let newRefresh, newRefresh.key == new?.key || isSame && newRefresh.key == connection?.key {
            return "This is the read-only key. Paste the key that you made for Refresh."
        }
        // Else a refresh key could go out with each read.
        if isSame, let new, new.key == refresher?.key { return "This is the refresh key. Paste the read-only key." }
        // Without the saved key, nobody can say that the new one is another key.
        if new == nil, connection == nil { return Problem.keychain.words.what }
        for (name, typed) in [("Read-only key", new), ("Refresh key", newRefresh)] {
            guard let typed, !Task.isCancelled else { continue }
            do { _ = try await answer(typed.accounts, refresh: typed == newRefresh) } catch { return "\(name): \(error.words.what)" }
        }
        return nil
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

    /// Drops the results of the read and of the refresh that run, and they send nothing more.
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
                    if outcome?.isOver(new, now: now) == true { outcome = nil }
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

    /// magpie asks the AI providers again. Only a click, a menu item, a VoiceOver action or a key press of the user calls
    /// it, and nothing repeats it.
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

    /// nil when a connect or a disconnect came.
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
            scope = try await answer(refresher.accounts, refresh: true)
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
        let outside = asked.filter { !scope.contains($0) }
        if outside.count < asked.count {
            do { _ = try await answer(request, refresh: true) } catch { failures.append(error.sentence) }
            guard revision == self.revision else { return nil }
        }
        // magpie asks the AI providers only for a value older than one minute.
        let old = outside.filter { $0.lastRead.map { Date().timeIntervalSince($0) >= 60 } ?? true }
        var pauses = 0
        if !old.isEmpty, let connection {
            // After the refresh, never together: magpie then does not ask again for what it just read.
            do {
                _ = try await answer(connection.plainQuotas, refresh: false)
                pauses = 7
            } catch { failures.append(error.sentence) }
            guard revision == self.revision else { return nil }
        }
        let end = ContinuousClock.now + .seconds(15)
        while true {
            let after: QuotaReply
            do {
                guard let reply = try await lastReading(revision) else { return nil }
                after = reply
            } catch { return revision == self.revision ? failed(failures + (failures.contains(error.sentence) ? [] : [error.sentence])) : nil }
            show(after)
            let isDone = after.results(of: old, since: before, clicked: clicked).allSatisfy { $0.result == .updated }
            guard !isDone, pauses > 0, ContinuousClock.now < end else {
                return QuotaOutcome(target: target, time: Date(), failures: failures, results: after.results(of: asked, since: before, clicked: clicked),
                                    isPlain: outside.count == asked.count)
            }
            // The plain read does not wait for the AI providers.
            pauses -= 1
            await pause(.seconds(2))
            guard revision == self.revision else { return nil }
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

    /// Reads each key that is not read yet. The refresh key counts only for the address beside it in its item.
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

    /// The last reading of magpie. nil when a connect or a disconnect came.
    private func lastReading(_ revision: Int) async throws(Problem) -> QuotaReply? {
        if connection == nil { await readKeys() }
        guard revision == self.revision else { return nil }
        guard let connection else { throw .keychain }
        async let quotas = body(connection.quotas, refresh: false)
        async let accounts = body(connection.accounts, refresh: false)
        let reply: QuotaReply
        do { reply = try await QuotaReply(quotas: quotas, accounts: accounts) } catch { throw error as? Problem ?? .badReply }
        return revision == self.revision ? reply : nil
    }

    /// The accounts of the answer. `refresh`: the request has the refresh key.
    private func answer(_ request: URLRequest, refresh: Bool) async throws(Problem) -> QuotaScope {
        let body = try await body(request, refresh: refresh)
        do { return try QuotaScope(accounts: body) } catch { throw .badReply }
    }

    /// A redirect is not followed, so it is an answer with a status other than 200.
    private func body(_ request: URLRequest, refresh: Bool) async throws(Problem) -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await fetch(request) } catch {
            throw switch (error as? URLError)?.code {
            case .appTransportSecurityRequiresSecureConnection: .blocked
            case .timedOut: .timeout
            default: .noAnswer
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { return data }
        log.info("magpie: status \(status)")
        throw switch status {
        case 401: refresh ? .refreshKeyRefused : .keyRefused
        case 403: refresh ? .refreshKeyLimited : .keyRefused
        default: .badReply
        }
    }

    /// Off the main thread, so a Keychain prompt never blocks the app. nil when the work throws.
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
