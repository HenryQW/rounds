import Foundation
import Observation
import RoundsCore

/// What each AI account of a magpie gateway has left (spec 2.12). The key lives only in the Keychain, the replies only
/// in memory. The log names the status code of a refused request, and nothing else of it.
@MainActor @Observable
final class QuotaStore {
    static let shared = QuotaStore()

    /// Why the last read gave nothing new.
    enum Problem: Error { case noAnswer, keyRefused, badReply, keychain }

    /// Where the key is kept; tests replace it. Runs on `keychainIO`.
    struct KeyStore: Sendable {
        var read: @Sendable () throws -> String? = { try KeychainItem.magpieKey.read().flatMap { String(data: $0, encoding: .utf8) } }
        var save: @Sendable (String) throws -> Void = { try KeychainItem.magpieKey.save(Data($0.utf8)) }
        var delete: @Sendable () throws -> Void = { try KeychainItem.magpieKey.delete() }
    }

    private static let addressKey = "magpieAddress"
    static let unsaved = "Could not save the magpie key to Keychain."
    static let unremoved = "Could not remove the magpie key from Keychain."

    /// nil while Rounds is not connected to magpie.
    private(set) var address: MagpieAddress?
    /// The last good reply and its time. A failed read keeps them.
    private(set) var reply: QuotaReply?
    private(set) var readAt: Date?
    private(set) var problem: Problem?
    /// The time for the states and ages, new at each round of `poll`.
    private(set) var now = Date()
    /// Whether a connect or a disconnect runs.
    private(set) var isChanging = false

    /// nil until the key is read.
    @ObservationIgnored private var connection: MagpieConnection?
    /// A new value with each connect and disconnect: the results of an older one are dropped.
    @ObservationIgnored private var revision = 0
    /// The revision that a read runs for.
    @ObservationIgnored private var reading: Int?
    @ObservationIgnored private let keys: KeyStore
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let defaults: UserDefaults

    init(keys: KeyStore = KeyStore(), defaults: UserDefaults = appDefaults,
         fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await OutboundSession.noRedirects.data(for: $0) }) {
        self.keys = keys
        self.defaults = defaults
        self.fetch = fetch
        address = defaults.string(forKey: Self.addressKey).flatMap { try? MagpieAddress($0) }
    }

    /// Saves the address and the key, then reads. Returns the sentence for the user when it could not save them.
    func connect(address text: String, key: String) async -> String? {
        let new: MagpieConnection
        do { new = try MagpieConnection(address: MagpieAddress(text), key: key) } catch { return error.text }
        guard !Demo.isOn, !isChanging else { return nil }
        isChanging = true
        revision += 1
        // The old address goes first: after a crash, the new key then has no address to go to.
        let old = defaults.string(forKey: Self.addressKey)
        defaults.removeObject(forKey: Self.addressKey)
        defaults.synchronize()
        let saved = await onKeychain { [keys] in try keys.save(new.key) }
        isChanging = false
        guard case .success = saved else {
            defaults.set(old, forKey: Self.addressKey)
            return Self.unsaved
        }
        defaults.set(new.address.url.absoluteString, forKey: Self.addressKey)
        use(new)
        await refresh()
        return nil
    }

    /// Returns the sentence for the user when the key stays in the Keychain; nothing changes then.
    func disconnect() async -> String? {
        guard !isChanging, address != nil else { return nil }
        isChanging = true
        revision += 1
        let deleted = await onKeychain { [keys] in try keys.delete() }
        isChanging = false
        guard case .success = deleted else { return Self.unremoved }
        defaults.removeObject(forKey: Self.addressKey)
        use(nil)
        return nil
    }

    /// Reads now and each 60 s, until the task is cancelled. After a Keychain failure only a new call of `refresh` or
    /// `poll` tries again, so a refused Keychain prompt does not come back each minute.
    func poll() async {
        now = Date()
        await refresh()
        while (try? await Task.sleep(for: .seconds(60))) != nil {
            now = Date()
            if problem != .keychain { await refresh() }
        }
    }

    /// One read at a time.
    func refresh() async {
        guard let address, !isChanging, reading != revision else { return }
        let revision = revision
        reading = revision
        defer { if reading == revision { reading = nil } }
        if connection == nil {
            let key = await onKeychain { [keys] in try keys.read() }
            guard revision == self.revision else { return }
            connection = (try? key.get()).flatMap { try? MagpieConnection(address: address, key: $0) }
        }
        let result: Result<QuotaReply, Problem>
        if let connection {
            async let quotas = body(connection.quotas)
            async let accounts = body(connection.accounts)
            do { result = .success(try await QuotaReply(quotas: quotas, accounts: accounts)) }
            catch { result = .failure(error as? Problem ?? .badReply) }
        } else {
            result = .failure(.keychain)
        }
        guard revision == self.revision, !Task.isCancelled else { return }
        now = Date()
        switch result {
        case .success(let new): (reply, readAt, problem) = (new, now, nil)
        case .failure(let failure): problem = failure
        }
    }

    private func use(_ new: MagpieConnection?) {
        (connection, address) = (new, new?.address)
        (reply, readAt, problem) = (nil, nil, nil)
    }

    /// The body of an answer with status 200. A redirect is not followed, so it is an answer with another status.
    private func body(_ request: URLRequest) async throws(Problem) -> Data {
        guard let (data, response) = try? await fetch(request) else { throw .noAnswer }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { return data }
        log.info("magpie: status \(status)")
        throw [401, 403].contains(status) ? .keyRefused : .badReply
    }

    /// Off the main thread, so a Keychain prompt never blocks the app.
    private func onKeychain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, any Error> {
        await withCheckedContinuation { done in keychainIO.async { done.resume(returning: Result { try work() }) } }
    }
}
