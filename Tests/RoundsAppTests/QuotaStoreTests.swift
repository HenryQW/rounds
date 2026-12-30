import Foundation
import Network
import Synchronization
import Testing
@testable import Rounds
@testable import RoundsCore

/// A magpie and a Keychain in memory. No test uses the network, and no test reads the Keychain.
private final class FakeMagpie: @unchecked Sendable {
    enum Answer { case status(Int, String), down, blocked, hang }

    private let lock = NSLock()
    private var _answer = Answer.status(200, #"{"data":[{"provider":"claude","kind":"subscription","alias":"Account A","windows":[]}]}"#)
    private var _requests: [URLRequest] = []
    private var _key: String? = "test-key"
    let suite = "rounds-quota-test-\(UUID().uuidString)"
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    var answer: Answer { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    var requests: [URLRequest] { lock.withLock { _requests } }
    var key: String? { get { lock.withLock { _key } } set { lock.withLock { _key = newValue } } }
    var address: String? { defaults.string(forKey: "magpieAddress") }

    init(address: String? = "http://localhost:3000") { defaults.set(address, forKey: "magpieAddress") }
    deinit { defaults.removePersistentDomain(forName: suite) }

    @MainActor func store(read: (@Sendable () -> String?)? = nil, save: (@Sendable (String) throws -> Void)? = nil) -> QuotaStore {
        QuotaStore(keys: .init(read: read ?? { self.key }, save: save ?? { self.key = $0 }, delete: { self.key = nil }), defaults: defaults) { request in
            self.lock.withLock { self._requests.append(request) }
            switch self.answer {
            case .status(let code, let body):
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            case .down: throw URLError(.cannotConnectToHost)
            case .blocked: throw URLError(.appTransportSecurityRequiresSecureConnection)
            case .hang:
                while case .hang = self.answer { try await Task.sleep(for: .milliseconds(10)) }
                throw URLError(.timedOut)
            }
        }
    }
}

private struct KeychainRefused: Error {}

@MainActor private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return predicate()
}

@Test @MainActor func aGoodReadThenNoAnswerKeepsTheValues() async {
    let magpie = FakeMagpie()
    let store = magpie.store()
    await store.refresh()
    #expect(store.reply?.accounts.map(\.name) == ["Account A"] && store.readAt != nil && store.problem == nil)
    let (reply, readAt) = (store.reply, store.readAt)
    magpie.answer = .down
    await store.refresh()
    #expect(store.problem == .noAnswer && store.reply == reply && store.readAt == readAt)
    magpie.answer = .status(200, #"{"data":[]}"#)
    await store.refresh()
    #expect(store.problem == nil && store.reply?.accounts.isEmpty == true)
}

@Test(arguments: [(401, "{}", QuotaStore.Problem.keyRefused), (403, "{}", .keyRefused), (302, #"{"data":[]}"#, .badReply), (500, "{}", .badReply), (200, "<html>", .badReply)])
@MainActor func anAnswerThatIsNotGoodNamesTheProblem(status: Int, body: String, problem: QuotaStore.Problem) async {
    let magpie = FakeMagpie()
    magpie.answer = .status(status, body)
    let store = magpie.store()
    await store.refresh()
    #expect(store.problem == problem && store.reply == nil)
}

/// With the real session, against a server on this Mac that redirects each request to itself.
@Test @MainActor func theKeyDoesNotFollowARedirect() async throws {
    let magpie = FakeMagpie(address: nil)
    let paths = Mutex<[String]>([])
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { connection in
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first
            paths.withLock { $0.append(path.map(String.init) ?? "") }
            let answer = "HTTP/1.1 302 Found\r\nLocation: /other\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    listener.start(queue: .global())
    defer { listener.cancel() }
    #expect(await waitUntil { listener.port.map { $0.rawValue != 0 } ?? false })
    magpie.defaults.set("http://127.0.0.1:\(try #require(listener.port).rawValue)", forKey: "magpieAddress")
    let store = QuotaStore(keys: .init(read: { "test-key" }, save: { _ in }, delete: {}), defaults: magpie.defaults)
    await store.refresh()
    #expect(store.problem == .badReply)
    #expect(paths.withLock { $0.sorted() } == ["/v1/magpie/accounts", "/v1/magpie/quotas?kept=1&holds=0"])
}

@Test @MainActor func aReadAsksOnlyForTheLastReadingOfMagpie() async {
    let magpie = FakeMagpie()
    await magpie.store().refresh()
    #expect(Set(magpie.requests.map(\.url!.absoluteString)) == ["http://localhost:3000/v1/magpie/quotas?kept=1&holds=0", "http://localhost:3000/v1/magpie/accounts"])
    #expect(magpie.requests.count == 2)
}

@Test @MainActor func aPageThatComesBackDuringAReadGetsItsResult() async {
    let magpie = FakeMagpie()
    magpie.answer = .hang
    let store = magpie.store()
    let left = Task { await store.poll() }
    #expect(await waitUntil { magpie.requests.count == 2 })
    left.cancel()
    let back = Task { await store.poll() }
    defer { back.cancel() }
    try? await Task.sleep(for: .milliseconds(50))
    magpie.answer = .down
    #expect(await waitUntil { store.problem == .noAnswer })
    await left.value
    #expect(magpie.requests.count == 2)
}

@Test @MainActor func anUnreadableKeySendsNothing() async {
    let magpie = FakeMagpie()
    magpie.key = nil
    let store = magpie.store()
    await store.refresh()
    #expect(store.problem == .keychain && magpie.requests.isEmpty)
}

@Test @MainActor func connectForgetsTheOldAddressBeforeItSavesTheKey() async {
    let magpie = FakeMagpie()
    let store = magpie.store(save: { key in
        #expect(magpie.address == nil)
        magpie.key = key
    })
    #expect(await store.connect(address: "https://magpie.example/", key: " new-key ") == nil)
    #expect(magpie.key == "new-key" && magpie.address == "https://magpie.example")
    await store.refresh()
    #expect(magpie.requests.count == 2)
    #expect(magpie.requests.allSatisfy { $0.url?.host() == "magpie.example" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer new-key" })
    #expect(store.reply != nil)
}

@Test @MainActor func aFailedKeychainWriteKeepsTheOldConnection() async {
    let magpie = FakeMagpie()
    let store = magpie.store(save: { _ in throw KeychainRefused() })
    #expect(await store.connect(address: "https://magpie.example", key: "new-key") == QuotaStore.unsaved)
    #expect(magpie.address == "http://localhost:3000" && store.address?.url.host() == "localhost")
    await store.refresh()
    #expect(magpie.requests.allSatisfy { $0.url?.host() == "localhost" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-key" })
}

@Test @MainActor func aResultForTheOldAddressIsDropped() async {
    let magpie = FakeMagpie()
    magpie.answer = .hang
    let store = magpie.store()
    let old = Task { await store.refresh() }
    #expect(await waitUntil { magpie.requests.count == 2 })
    magpie.answer = .status(200, #"{"data":[]}"#)
    #expect(await store.connect(address: "https://magpie.example", key: "new-key") == nil)
    await store.refresh()
    #expect(store.reply != nil && magpie.requests.count == 4)
    await old.value
    #expect(store.problem == nil && store.reply != nil)
}

@Test @MainActor func disconnectRemovesEverything() async {
    let magpie = FakeMagpie()
    let store = magpie.store()
    await store.refresh()
    #expect(await store.disconnect() == nil)
    #expect(magpie.key == nil && magpie.address == nil && store.address == nil && store.reply == nil)
    await store.refresh()
    #expect(magpie.requests.count == 2)
}

@Test @MainActor func aDisconnectDropsTheReadThatRuns() async {
    let magpie = FakeMagpie()
    magpie.answer = .hang
    let store = magpie.store()
    let read = Task { await store.refresh() }
    #expect(await waitUntil { magpie.requests.count == 2 })
    #expect(await store.disconnect() == nil)
    magpie.answer = .down
    await read.value
    #expect(store.address == nil && store.reply == nil && store.problem == nil)
}

@Test @MainActor func aDisconnectWhileTheKeyIsReadSendsNothing() async {
    let magpie = FakeMagpie()
    let isReading = Mutex(false), gate = DispatchSemaphore(value: 0)
    let store = magpie.store(read: {
        isReading.withLock { $0 = true }
        gate.wait()
        return "test-key"
    })
    let read = Task { await store.refresh() }
    #expect(await waitUntil { isReading.withLock { $0 } })
    let disconnect = Task { await store.disconnect() }
    #expect(await waitUntil { store.isChanging })
    gate.signal()
    #expect(await disconnect.value == nil)
    await read.value
    #expect(magpie.requests.isEmpty && store.address == nil && store.problem == nil)
}

@Test @MainActor func aRequestThatMacOSBlocksIsNotAServerThatDoesNotAnswer() async {
    let magpie = FakeMagpie()
    magpie.answer = .blocked
    let store = magpie.store()
    await store.refresh()
    #expect(store.problem == .blocked)
}

@Test @MainActor func aWrongAddressOrKeyIsRefusedBeforeAnyChange() async {
    let magpie = FakeMagpie()
    let store = magpie.store()
    #expect(await store.connect(address: "http://magpie.example", key: "new-key") != nil)
    #expect(await store.connect(address: "https://magpie.example", key: "new key") != nil)
    #expect(magpie.key == "test-key" && magpie.address == "http://localhost:3000" && magpie.requests.isEmpty)
}
