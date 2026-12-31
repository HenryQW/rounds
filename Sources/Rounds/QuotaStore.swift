import CryptoKit
import Foundation
import Observation
import RoundsCore

/// What each AI account of a magpie gateway has left (spec 2.12). The key lives only in the Keychain, the replies only
/// in memory. The log names the status code of a refused request, and nothing else of it.
@MainActor @Observable
final class QuotaStore {
    static let shared = QuotaStore()

    enum Problem: Error { case noAnswer, blocked, keyRefused, badReply, keychain }

    /// Runs on `keychainIO`; tests replace it.
    struct KeyStore: Sendable {
        var read: @Sendable () throws -> String? = { try KeychainItem.magpieKey.read().flatMap { String(data: $0, encoding: .utf8) } }
        var save: @Sendable (String) throws -> Void = { try KeychainItem.magpieKey.save(Data($0.utf8)) }
        var delete: @Sendable () throws -> Void = { try KeychainItem.magpieKey.delete() }
    }

    private static let addressKey = "magpieAddress", hiddenKey = "magpieHidden"
    static let unsaved = "Could not save the magpie key to Keychain."
    static let unremoved = "Could not remove the magpie key from Keychain."

    /// nil while Rounds is not connected to magpie.
    private(set) var address: MagpieAddress?
    /// A failed read keeps the last good reply and its time.
    private(set) var reply: QuotaReply?
    private(set) var readAt: Date?
    private(set) var problem: Problem?
    /// The time for the states and ages.
    private(set) var now = Date()
    private(set) var isChanging = false
    /// `MagpieAddress.hiddenKey` of each hidden account, also of another magpie and of an account that magpie does not send now.
    private var hiddenKeys: [String]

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
        hiddenKeys = defaults.stringArray(forKey: Self.hiddenKey) ?? []
    }

    /// The accounts of the last reply that the user hid on this Mac.
    var hidden: Set<QuotaAccount.ID> {
        guard let address, let reply, !hiddenKeys.isEmpty else { return [] }
        return Set(reply.accounts.filter { $0.pin.map { hiddenKeys.contains(address.hiddenKey(pin: $0)) } ?? false }.map(\.id))
    }

    /// Does nothing for an account with no pin: its id can go to another account.
    func setHidden(_ account: QuotaAccount, _ hidden: Bool) {
        guard let key = account.pin.flatMap({ address?.hiddenKey(pin: $0) }) else { return }
        hiddenKeys.removeAll { $0 == key }
        if hidden { hiddenKeys.append(key) }
        defaults.set(hiddenKeys, forKey: Self.hiddenKey)
    }

    /// The caller refreshes. Returns the sentence for the user when the input is not valid or the save fails.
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
        return nil
    }

    /// Returns the sentence for the user when the key stays in the Keychain; nothing changes then.
    func disconnect() async -> String? {
        guard !Demo.isOn, !isChanging, address != nil else { return nil }
        isChanging = true
        revision += 1
        let deleted = await onKeychain { [keys] in try keys.delete() }
        isChanging = false
        guard case .success = deleted else { return Self.unremoved }
        defaults.removeObject(forKey: Self.addressKey)
        use(nil)
        return nil
    }

    /// After a Keychain failure only a new call of `refresh` or `poll` tries again, so a refused Keychain prompt does
    /// not come back each minute.
    func poll() async {
        now = Date()
        // In a task of its own: a page that goes during a read must not drop it, because the next page skips its read then.
        await Task { await refresh() }.value
        while (try? await Task.sleep(for: .seconds(60))) != nil {
            now = Date()
            if problem != .keychain { await Task { await refresh() }.value }
        }
    }

    func refresh() async {
        guard !Demo.isOn, let address, !isChanging, reading != revision else { return }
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
        guard revision == self.revision else { return }
        now = Date()
        switch result {
        case .success(let new): (reply, readAt, problem) = (new, now, nil)
        case .failure(let failure): problem = failure
        }
    }

    /// Demo mode shows made-up values, and reads neither magpie nor the Keychain.
    func setDemo(address: MagpieAddress, reply: QuotaReply?, readAt: Date?, problem: Problem?) {
        (self.address, self.reply, self.readAt, self.problem) = (address, reply, readAt, problem)
    }

    private func use(_ new: MagpieConnection?) {
        (connection, address) = (new, new?.address)
        (reply, readAt, problem) = (nil, nil, nil)
    }

    /// A redirect is not followed, so it is an answer with a status other than 200.
    private func body(_ request: URLRequest) async throws(Problem) -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await fetch(request) } catch {
            throw (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection ? .blocked : .noAnswer
        }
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

extension MagpieAddress {
    /// A hash, so the settings hold no address and no pin. An address cannot contain the line break. One server gives one
    /// key, also with its name in another case or with the default port.
    func hiddenKey(pin: String) -> String {
        var server = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if server.port == (server.scheme == "https" ? 443 : 80) { server.port = nil }
        return SHA256.hash(data: Data("\(server.string!.lowercased())\n\(pin)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
