import Foundation
import Network
import Synchronization
import TestDefaults
import Testing
@testable import Rounds
@testable import RoundsCore

/// A magpie and a Keychain in memory. No test uses the network, and no test reads the Keychain.
final class FakeMagpie: @unchecked Sendable {
    /// `hang`: until the test gives another answer. `late`: a good answer that comes just after a cancel.
    enum Answer { case status(Int, String), down, blocked, hang, timeout, late }

    private let lock = NSLock()
    private var _answer = Answer.status(200, #"{"data":[{"provider":"claude","kind":"subscription","alias":"Account A","windows":[]}]}"#)
    private var _routes: [String: [Answer]] = [:]
    private var _requests: [URLRequest] = []
    private var _keys: [String: String] = ["magpie": "test-key"]
    private var _refused: Set<String> = []
    private var _isLate = false
    let defaults = MemoryDefaults()

    var answer: Answer { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }
    /// In order, then the last one again. `answer` is for each other route, but "kind" goes by the key: one with "refresh" in it has full access.
    var routes: [String: [Answer]] { get { lock.withLock { _routes } } set { lock.withLock { _routes = newValue } } }
    var requests: [URLRequest] { lock.withLock { _requests } }
    var keys: [String: String] { get { lock.withLock { _keys } } set { lock.withLock { _keys = newValue } } }
    var key: String? { get { keys["magpie"] } set { keys["magpie"] = newValue } }
    /// "read magpie", "save magpierefresh": what the Keychain refuses.
    var refused: Set<String> { get { lock.withLock { _refused } } set { lock.withLock { _refused = newValue } } }
    /// The 15 s of a refresh are over. The pause between two reads takes no time.
    var isLate: Bool { get { lock.withLock { _isLate } } set { lock.withLock { _isLate = newValue } } }
    var address: String? { defaults.string(forKey: "magpieAddress") }

    init(address: String? = "http://localhost:3000") { defaults.set(address, forKey: "magpieAddress") }

    static func route(_ request: URLRequest) -> String {
        if request.url?.path().hasSuffix("refresh") == true { return request.httpMethod == "POST" ? "refresh" : "kind" }
        if request.url?.path().hasSuffix("quotas") == true { return request.url?.query() == nil ? "plain" : "kept" }
        return key(request).contains("refresh") ? "scope" : "accounts"
    }

    static func key(_ request: URLRequest) -> String { String(request.value(forHTTPHeaderField: "Authorization")?.dropFirst("Bearer ".count) ?? "") }

    /// Without the reads of each minute.
    var asked: [String] {
        requests.map { (Self.route($0), $0.url?.query()) }.filter { !["kept", "accounts"].contains($0.0) }.map { [$0.0, $0.1].compactMap { $0 }.joined(separator: " ") }
    }

    private func check(_ what: String, _ item: KeychainItem) throws { if refused.contains("\(what) \(item.account)") { throw KeychainRefused() } }

    @MainActor func store(read: (@Sendable (KeychainItem) -> String?)? = nil, save: (@Sendable (KeychainItem, String) throws -> Void)? = nil) -> QuotaStore {
        let keys = QuotaStore.KeyStore(
            read: read ?? { try self.check("read", $0); return self.keys[$0.account] },
            save: save ?? { try self.check("save", $0); self.keys[$0.account] = $1 },
            delete: { try self.check("delete", $0); self.keys[$0.account] = nil })
        return QuotaStore(keys: keys, defaults: defaults, fetch: { request in
            let route = Self.route(request)
            let next = { self.lock.withLock { () -> Answer in
                guard let answers = self._routes[route], let first = answers.first else {
                    if route != "kind" { return self._answer }
                    return Self.key(request).contains("refresh") ? .status(404, "{}") : .status(403, #"{"error":{"code":"gateway_key_read_only"}}"#)
                }
                return first
            } }
            self.lock.withLock { self._requests.append(request) }
            let answer = next()
            if case .hang = answer { while case .hang = next() { try await Task.sleep(for: .milliseconds(10)) } }
            self.lock.withLock { if self._routes[route]?.count ?? 0 > 1 { self._routes[route]?.removeFirst() } }
            switch answer {
            case .status(let code, let body):
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            case .down: throw URLError(.networkConnectionLost)
            case .blocked: throw URLError(.appTransportSecurityRequiresSecureConnection)
            case .hang, .timeout: throw URLError(.timedOut)
            case .late:
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }, pause: { duration in
            while duration > .seconds(2), !self.isLate, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        })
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
    await store.read()
    #expect(store.reply?.accounts.map(\.name) == ["Account A"] && store.readAt != nil && store.problem == nil)
    let (reply, readAt) = (store.reply, store.readAt)
    magpie.answer = .down
    await store.read()
    #expect(store.problem == .noAnswer && store.reply == reply && store.readAt == readAt)
    magpie.answer = .status(200, #"{"data":[]}"#)
    await store.read()
    #expect(store.problem == nil && store.reply?.accounts.isEmpty == true)
}

@Test(arguments: [(401, "{}", QuotaStore.Problem.keyRefused), (403, "{}", .keyRefused), (302, #"{"data":[]}"#, .badReply), (500, "{}", .badReply), (200, "<html>", .badReply)])
@MainActor func anAnswerThatIsNotGoodNamesTheProblem(status: Int, body: String, problem: QuotaStore.Problem) async {
    let magpie = FakeMagpie()
    magpie.answer = .status(status, body)
    let store = magpie.store()
    await store.read()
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
    let store = QuotaStore(keys: .init(read: { $0.account == "magpie" ? "test-key" : nil }, save: { _, _ in }, delete: { _ in }), defaults: magpie.defaults)
    await store.read()
    #expect(store.problem == .badReply)
    #expect(paths.withLock { $0.sorted() } == ["/v1/magpie/accounts", "/v1/magpie/quotas?kept=1&holds=0"])
}

@Test @MainActor func aReadAsksOnlyForTheLastReadingOfMagpie() async {
    let magpie = FakeMagpie()
    await magpie.store().read()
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
    #expect(await waitUntil { store.problem == .timeout })
    await left.value
    #expect(magpie.requests.count == 2)
}

@Test @MainActor func anUnreadableKeySendsNothing() async {
    let magpie = FakeMagpie()
    magpie.key = nil
    let store = magpie.store()
    await store.read()
    #expect(store.problem == .keychain && magpie.requests.isEmpty)
}

@Test @MainActor func connectForgetsTheOldAddressBeforeItSavesTheKey() async {
    let magpie = FakeMagpie()
    let store = magpie.store(save: { item, key in
        #expect(magpie.address == nil && item.account == "magpie")
        magpie.key = key
    })
    #expect(await store.connect(address: "https://magpie.example/", key: " new-key ", refreshKey: " ") == nil)
    #expect(magpie.key == "new-key" && magpie.address == "https://magpie.example")
    await store.read()
    #expect(magpie.requests.count == 4)
    #expect(magpie.requests.allSatisfy { $0.url?.host() == "magpie.example" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer new-key" })
    #expect(store.reply != nil)
}

@Test @MainActor func aFailedKeychainWriteKeepsTheOldConnection() async {
    let magpie = FakeMagpie()
    let store = magpie.store(save: { _, _ in throw KeychainRefused() })
    #expect(await store.connect(address: "https://magpie.example", key: "new-key", refreshKey: "") == QuotaStore.unsaved)
    #expect(magpie.address == "http://localhost:3000" && store.address?.url.host() == "localhost")
    await store.read()
    #expect(magpie.requests.dropFirst(2).allSatisfy { $0.url?.host() == "localhost" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-key" })
}

@Test @MainActor func aResultForTheOldAddressIsDropped() async {
    let magpie = FakeMagpie()
    magpie.answer = .hang
    let store = magpie.store()
    let old = Task { await store.read() }
    #expect(await waitUntil { magpie.requests.count == 2 })
    magpie.answer = .status(200, #"{"data":[]}"#)
    #expect(await store.connect(address: "https://magpie.example", key: "new-key", refreshKey: "") == nil)
    await store.read()
    #expect(store.reply != nil && magpie.requests.count == 6)
    await old.value
    #expect(store.problem == nil && store.reply != nil)
}

@Test @MainActor func disconnectRemovesEverything() async {
    let magpie = FakeMagpie()
    let store = magpie.store()
    await store.read()
    #expect(await store.disconnect() == nil)
    #expect(magpie.key == nil && magpie.address == nil && store.address == nil && store.reply == nil)
    await store.read()
    #expect(magpie.requests.count == 2)
}

@Test @MainActor func aDisconnectDropsTheReadThatRuns() async {
    let magpie = FakeMagpie()
    magpie.answer = .hang
    let store = magpie.store()
    let read = Task { await store.read() }
    #expect(await waitUntil { magpie.requests.count == 2 })
    #expect(await store.disconnect() == nil)
    magpie.answer = .down
    await read.value
    #expect(store.address == nil && store.reply == nil && store.problem == nil)
}

@Test @MainActor func aDisconnectWhileTheKeyIsReadSendsNothing() async {
    let magpie = FakeMagpie()
    let isReading = Mutex(false), gate = DispatchSemaphore(value: 0)
    let store = magpie.store(read: { _ in
        isReading.withLock { $0 = true }
        gate.wait()
        return "test-key"
    })
    let read = Task { await store.read() }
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
    await store.read()
    #expect(store.problem == .blocked)
}

@Test @MainActor func aWrongAddressOrKeyIsRefusedBeforeAnyChange() async {
    let magpie = FakeMagpie()
    let store = magpie.store()
    #expect(await store.connect(address: "http://magpie.example", key: "new-key", refreshKey: "") != nil)
    #expect(await store.connect(address: "https://magpie.example", key: "new key", refreshKey: "") != nil)
    #expect(magpie.key == "test-key" && magpie.address == "http://localhost:3000" && magpie.requests.isEmpty)
}

/// A store with an answer of the magpie at `address`: an account for each pin, by its name.
@MainActor private func store(_ defaults: MemoryDefaults, _ accounts: KeyValuePairs<String, String>, at address: String = "https://magpie.example") throws -> QuotaStore {
    let store = QuotaStore(keys: .init(read: { _ in nil }, save: { _, _ in }, delete: { _ in }), defaults: defaults) { _ in throw URLError(.notConnectedToInternet) }
    try show(accounts, in: store, at: address)
    return store
}

@MainActor private func show(_ accounts: KeyValuePairs<String, String>, in store: QuotaStore, at address: String = "https://magpie.example") throws {
    let items = accounts.map { ["provider": "claude", "pin": $0.key, "alias": $0.value] }
    let reply = try QuotaReply(quotas: JSONSerialization.data(withJSONObject: ["data": items]), accounts: Data(#"{"data":[]}"#.utf8))
    store.setDemo(address: try MagpieAddress(address), reply: reply, readAt: nil, problem: nil)
}

@MainActor private func setHidden(_ pin: String, _ hidden: Bool, in store: QuotaStore) throws {
    store.setHidden(try #require(store.reply?.accounts.first { $0.pin == pin }), hidden)
}

@Test @MainActor func aHiddenAccountStaysHiddenWithANewNameAndPlace() throws {
    let defaults = MemoryDefaults()
    try setHidden("claude/2", true, in: store(defaults, ["claude/1": "A", "claude/2": "B", "claude/3": "C"]))
    #expect(try store(defaults, ["claude/3": "B", "claude/2": "Z", "claude/1": "A"]).hidden == ["claude/2"])
}

@Test(arguments: [
    ("https://magpie.example", "HTTPS://Magpie.Example:443/", true), ("http://localhost:80", "LOCALHOST", true),
    ("https://magpie.example", "https://other.example", false), ("https://magpie.example", "https://magpie.example:8443", false), ("http://localhost:443", "http://localhost", false),
])
@MainActor func anAccountIsHiddenOnlyForItsServer(first: String, second: String, isHidden: Bool) throws {
    let defaults = MemoryDefaults()
    try setHidden("claude/1", true, in: store(defaults, ["claude/1": "A"], at: first))
    #expect(try store(defaults, ["claude/1": "A"], at: second).hidden == (isHidden ? ["claude/1"] : []))
}

@Test @MainActor func anotherChangeKeepsAHiddenAccountThatMagpieDoesNotSend() async throws {
    let store = try store(MemoryDefaults(), ["claude/1": "A", "claude/2": "B"])
    try setHidden("claude/2", true, in: store)
    try show(["claude/1": "A"], in: store)
    #expect(store.hidden.isEmpty)
    try setHidden("claude/1", true, in: store)
    try setHidden("claude/1", false, in: store)
    #expect(await store.disconnect() == nil)
    try show(["claude/1": "A", "claude/2": "B"], in: store)
    #expect(store.hidden == ["claude/2"])
}

@Test @MainActor func theSettingsHoldOnlyAHashOfAHiddenAccount() throws {
    let defaults = MemoryDefaults()
    let store = try store(defaults, ["claude/1": "a@example.com", "": "b@example.com"])
    for account in try #require(store.reply).accounts { store.setHidden(account, true) }
    let keys = try #require(defaults.stringArray(forKey: "magpieHidden"))
    #expect(keys.count == 1 && keys[0].wholeMatch(of: /[0-9a-f]{64}/) != nil)
}

private let refreshItem = "http://localhost:3000\ntest-refresh"

private func cards(_ one: Double, _ two: Double, _ codex: Double, more: String = "", now: Date = Date()) -> FakeMagpie.Answer {
    let list = [("claude", "claude/1", "a+b&c d@example.com", one), ("claude", "claude/2", "b@example.com", two), ("codex", "codex/1", "a@example.com", codex)].map { service, pin, user, age in
        let readAt = now.addingTimeInterval(-age).formatted(.iso8601)
        return #"{"provider":"\#(service)","pin":"\#(pin)","user":"\#(user)","alias":"Alias \#(pin)","readAt":"\#(readAt)","windows":[{"name":"5 hours","remaining":50}]}"#
    }
    return .status(200, #"{"data":[\#(list.joined(separator: ","))\#(more)]}"#)
}

private let ok = FakeMagpie.Answer.status(200, #"{"data":[]}"#)

private extension FakeMagpie {
    /// `before` answers two reads: the first one and the base line.
    static func withRefresh(before: Answer = cards(600, 600, 600), after: [Answer] = [cards(-1, -1, -1)]) -> FakeMagpie {
        let magpie = FakeMagpie()
        magpie.keys["magpierefresh"] = refreshItem
        magpie.answer = ok
        magpie.routes = ["kept": [before, before] + after, "scope": [.status(200, #"{"data":[{"provider":"claude","pin":"claude/1"},{"provider":"codex","pin":"codex/1"}]}"#)]]
        return magpie
    }
}

@MainActor private func target(_ name: String, _ store: QuotaStore) throws -> RefreshTarget {
    switch name {
    case "all": .all
    case "claude", "codex": .service(name)
    default: .account(try #require(store.reply?.accounts.first { $0.pin == name }))
    }
}

@MainActor private func results(_ store: QuotaStore) -> [String: QuotaResult] {
    Dictionary(uniqueKeysWithValues: (store.outcome?.results ?? []).map { ($0.account.pin ?? "", $0.result) })
}

@Test(arguments: [
    ("claude/1", ["scope", "refresh provider=claude&user=a%2Bb%26c%20d%40example.com"], ["claude/1"]),
    ("claude/2", ["scope", "plain"], ["claude/2"]),
    ("claude", ["scope", "refresh provider=claude", "plain"], ["claude/1", "claude/2"]),
    ("codex", ["scope", "refresh provider=codex"], ["codex/1"]),
    ("all", ["scope", "refresh", "plain"], ["claude/1", "claude/2", "codex/1"]),
])
@MainActor func aRefreshAsksOnlyForItsTarget(name: String, asked: [String], updated: [String]) async throws {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    await store.refresh(try target(name, store))?.value
    #expect(magpie.asked == asked)
    #expect(results(store) == Dictionary(uniqueKeysWithValues: updated.map { ($0, .updated) }) && store.outcome?.failures == [] && store.refreshing == nil)
    for request in magpie.requests {
        #expect(request.url?.host() == "localhost" && request.url?.port == 3000)
        #expect(FakeMagpie.key(request) == (["scope", "refresh"].contains(FakeMagpie.route(request)) ? "test-refresh" : "test-key"))
    }
}

@Test @MainActor func aPageThatOpensAsksNoProvider() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    let page = Task { await store.poll() }
    #expect(await waitUntil { store.reply != nil && store.refreshKey == .set })
    page.cancel()
    await page.value
    #expect(magpie.asked.isEmpty && magpie.requests.count == 2)
}

@Test @MainActor func oneRefreshRunsAtATimeAndNoReadBesideIt() async throws {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.routes["refresh"] = [.hang, ok]
    let first = store.refresh(.service("codex"))
    #expect(await waitUntil { magpie.asked.count == 2 })
    let count = magpie.requests.count
    #expect(store.refresh(.all) == nil && !store.canRefresh(.all) && store.refreshing == .service("codex"))
    await store.read()
    #expect(magpie.requests.count == count)
    magpie.routes["refresh"] = [ok]
    await first?.value
    #expect(magpie.asked == ["scope", "refresh provider=codex"] && store.canRefresh(.all))
}

@Test @MainActor func aRefreshWaitsForTheReadThatRuns() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    let (kept, count) = (magpie.routes["kept"] ?? [], magpie.requests.count)
    magpie.routes["kept"] = [.hang]
    let read = Task { await store.read() }
    #expect(await waitUntil { magpie.requests.count == count + 2 })
    let refresh = store.refresh(.service("codex"))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(magpie.requests.count == count + 2 && store.refreshing != nil)
    magpie.routes["kept"] = [.down] + kept
    await read.value
    await refresh?.value
    #expect(results(store) == ["codex/1": .updated])
}

/// magpie answers the plain read before it asks the AI providers.
@Test @MainActor func thePlainReadWaitsForTheNewValue() async throws {
    let old = cards(600, 600, 600), magpie = FakeMagpie.withRefresh(before: old, after: [old, old, cards(600, -1, 600)])
    let store = magpie.store()
    await store.read()
    await store.refresh(try target("claude/2", store))?.value
    #expect(magpie.asked == ["scope", "plain"] && results(store) == ["claude/2": .updated])
}

@Test(arguments: ["no new value", "no answer", "no answer at all"]) @MainActor func theReadsAfterARefreshEndTogether(why: String) async throws {
    let old = cards(600, 600, 600), store: QuotaStore
    let magpie = FakeMagpie.withRefresh(before: old, after: ["no new value": [old], "no answer": [old, .hang]][why] ?? [.hang])
    store = magpie.store()
    await store.read()
    let refresh = store.refresh(try target("claude/2", store))
    #expect(await waitUntil { magpie.requests.filter { FakeMagpie.route($0) == "kept" }.count >= (why == "no answer" ? 4 : 3) })
    #expect(store.refreshing != nil)
    magpie.isLate = true
    #expect(await waitUntil { store.refreshing == nil })
    // Ends a refresh that goes on.
    magpie.routes["kept"] = [cards(-1, -1, -1)]
    await refresh?.value
    #expect(results(store) == (why == "no answer at all" ? [:] : ["claude/2": .notUpdated]))
    #expect(store.outcome?.failures == (why == "no answer at all" ? [timeout] : []) && store.reply != nil)
}

@Test @MainActor func theSameFailureIsSaidOneTime() async {
    let magpie = FakeMagpie.withRefresh(after: [.down]), store = magpie.store()
    await store.read()
    (magpie.routes["refresh"], magpie.routes["plain"]) = ([.down], [.down])
    await store.refresh(.all)?.value
    #expect(store.outcome?.failures == [noAnswer])
}

@Test @MainActor func magpieIsNotAskedForAnOutsideAccountThatItJustRead() async throws {
    let young = cards(600, 20, 600), magpie = FakeMagpie.withRefresh(before: young, after: [young]), store = magpie.store()
    await store.read()
    await store.refresh(try target("claude/2", store))?.value
    #expect(magpie.asked == ["scope"] && results(store) == ["claude/2": .justUpdated] && store.outcome?.isPlain == true)
}

private let timeout = "magpie did not answer in time.", noAnswer = "magpie does not answer.", badReply = "magpie sent a reply that Rounds cannot read."
private let refused = "magpie refused the refresh key. Set a new one in Connection."
private let limited = "The refresh key cannot refresh. It needs full access, and quotas on if it has a limit."

@Test(arguments: ["scope", "refresh"], [
    (FakeMagpie.Answer.status(401, "secret words"), refused), (.status(403, "secret words"), limited), (.timeout, timeout), (.down, noAnswer),
    (.status(200, "<html>"), badReply), (.status(200, #"{"ok":true}"#), badReply), (.status(500, ""), badReply),
])
@MainActor func aFailureOfTheRefreshKeyHasItsWords(route: String, failure: (FakeMagpie.Answer, String)) async {
    let old = cards(600, 600, 600), magpie = FakeMagpie.withRefresh(before: old, after: [old]), store = magpie.store()
    await store.read()
    let reply = store.reply
    magpie.routes[route] = [failure.0]
    await store.refresh(.service("codex"))?.value
    #expect(store.outcome?.failures == [failure.1] && store.reply == reply && store.refreshing == nil)
    #expect(magpie.asked == (route == "scope" ? ["scope"] : ["scope", "refresh provider=codex"]))
    #expect(results(store) == (route == "scope" ? [:] : ["codex/1": .notUpdated]))
}

@Test @MainActor func noRefreshGoesOutWithoutABaseLine() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    let reply = store.reply
    magpie.routes["kept"] = [.status(403, "")]
    await store.refresh(.all)?.value
    #expect(magpie.asked.isEmpty && store.outcome?.failures == ["magpie refused the key. Set a new key in Connection."] && store.reply == reply)
}

@Test @MainActor func aRefreshThatFailsCanStillHaveNewValues() async {
    let magpie = FakeMagpie.withRefresh(after: [cards(-1, -1, 600)]), store = magpie.store()
    await store.read()
    (magpie.routes["refresh"], magpie.routes["plain"]) = ([.timeout], [.status(500, "")])
    await store.refresh(.all)?.value
    #expect(store.outcome?.failures == [timeout, badReply])
    #expect(results(store) == ["claude/1": .updated, "claude/2": .updated, "codex/1": .notUpdated])
}

@Test @MainActor func nothingCountsAsUpdatedWhenTheLastReadFails() async {
    let magpie = FakeMagpie.withRefresh(after: [.down]), store = magpie.store()
    await store.read()
    let readAt = store.readAt
    await store.refresh(.service("codex"))?.value
    #expect(magpie.asked.count == 2 && store.outcome?.failures == [noAnswer] && results(store).isEmpty && store.readAt == readAt && store.reply != nil)
}

@Test(arguments: ["", #",{"provider":"claude","pin":"claude/4","user":"A+B&C D@example.com","alias":"Alias claude/4"}"#])
@MainActor func anAccountThatMagpieCannotNameNowIsNotAsked(more: String) async throws {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.routes["kept"] = [more.isEmpty ? ok : cards(600, 600, 600, more: more)]
    await store.refresh(try target("claude/1", store))?.value
    #expect(magpie.asked == ["scope"])
    #expect(more.isEmpty ? results(store) == ["claude/1": .notUpdated] : store.outcome?.failures == [RefreshOff.cannotName.words])
}

@Test(arguments: [nil, "https://other.example\ntest-refresh", "http://localhost:3000", "test-refresh"])
@MainActor func aRefreshKeyOfAnotherAddressIsNotUsed(item: String?) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    magpie.keys["magpierefresh"] = item
    await store.read()
    #expect(store.refreshKey == .none && store.refresh(.all) == nil && magpie.asked.isEmpty && store.problem == nil)
}

@Test @MainActor func aClickReadsARefusedRefreshKeyAgain() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    magpie.refused = ["read magpierefresh"]
    await store.read()
    #expect(store.refreshKey == .unknown && store.canRefresh(.all) && store.problem == nil)
    await store.refresh(.service("codex"))?.value
    #expect(store.outcome?.failures == [QuotaStore.unreadRefresh] && magpie.asked.isEmpty)
    magpie.refused = []
    await store.refresh(.service("codex"))?.value
    #expect(results(store) == ["codex/1": .updated] && store.refreshKey == .set)
}

@MainActor private func expect(_ magpie: FakeMagpie, _ store: QuotaStore, address: String, key: String, item: String?, refreshKey: QuotaStore.RefreshKey, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(magpie.address == address && store.address?.url.absoluteString == address, sourceLocation: sourceLocation)
    #expect(magpie.key == key && magpie.keys["magpierefresh"] == item && store.refreshKey == refreshKey && !store.isChanging, sourceLocation: sourceLocation)
}

@Test @MainActor func theSameServerKeepsTheKeyThatIsNotTyped() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    #expect(await store.connect(address: "HTTP://LOCALHOST:3000/", key: "", refreshKey: "refresh-2") == nil)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: "http://localhost:3000\nrefresh-2", refreshKey: .set)
    #expect(await store.connect(address: "localhost:3000", key: "key-2", refreshKey: "") == nil)
    expect(magpie, store, address: "http://localhost:3000", key: "key-2", item: "http://localhost:3000\nrefresh-2", refreshKey: .set)
    #expect(magpie.requests.map(FakeMagpie.key) == ["refresh-2", "refresh-2", "key-2", "key-2"])
    // The new keys work at once, not only after the next start.
    await store.read()
    await store.refresh(.service("codex"))?.value
    #expect(Set(magpie.requests.dropFirst(4).map(FakeMagpie.key)) == ["key-2", "refresh-2"])
}

@Test @MainActor func aNewServerNeedsItsOwnKeys() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    #expect(await store.connect(address: "https://magpie.example", key: "", refreshKey: "refresh-2") != nil)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: .set)
    #expect(await store.connect(address: "https://magpie.example", key: "key-2", refreshKey: "") == nil)
    expect(magpie, store, address: "https://magpie.example", key: "key-2", item: nil, refreshKey: .none)
    #expect(magpie.requests.filter { $0.url?.host() == "magpie.example" }.map(FakeMagpie.key) == ["key-2", "key-2"])
}

@Test(arguments: [
    ("refresh-2", "", FakeMagpie.Answer.status(401, ""), "Refresh key: magpie refused the refresh key."), ("refresh-2", "", .status(403, ""), "Refresh key: " + limited),
    ("refresh-2", "", .status(200, "<html>"), "Refresh key: " + badReply), ("refresh-2", "key-2", .timeout, "Refresh key: " + timeout),
    ("", "key-2", .status(401, ""), "Read-only key: magpie refused the key."),
])
@MainActor func aKeyThatFailsItsTestIsNotSaved(refresh: String, key: String, answer: FakeMagpie.Answer, words: String) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.routes[refresh.isEmpty ? "accounts" : "scope"] = [answer]
    #expect(await store.connect(address: "localhost:3000", key: key, refreshKey: refresh) == words)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: .set)
    #expect(store.reply != nil)
}

private let swapped = "The keys are in the wrong fields.", canDoMore = "The read-only key can do more than read.", canOnlyRead = "The refresh key can only read."

/// `refused`: what the Keychain does not give, so no saved key is there to compare with.
@Test(arguments: [("refresh-2", "key-2", swapped), ("same", "same", canOnlyRead), ("same-refresh", "same-refresh", canDoMore), ("", "test-key", canOnlyRead), ("test-refresh", "", canDoMore)],
      [[], ["read magpierefresh"]] as [Set<String>])
@MainActor func eachKeyHasItsOwnField(typed: (key: String, refresh: String, words: String), refused: Set<String>) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    magpie.refused = refused
    await store.read()
    #expect(await store.connect(address: "localhost:3000", key: typed.key, refreshKey: typed.refresh)?.hasPrefix(typed.words) == true)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: refused.isEmpty ? .set : .unknown)
    #expect(magpie.requests.allSatisfy { $0.httpMethod == "GET" })
}

@Test @MainActor func theFirstConnectRefusesSwappedKeysAndTakesTheRightPair() async {
    let magpie = FakeMagpie(address: nil), store = magpie.store()
    magpie.keys = [:]
    #expect(await store.connect(address: "localhost:3000", key: "refresh-2", refreshKey: "key-2")?.hasPrefix(swapped) == true)
    #expect(magpie.keys.isEmpty && magpie.address == nil && store.address == nil)
    #expect(await store.connect(address: "localhost:3000", key: "key-2", refreshKey: "refresh-2") == nil)
    expect(magpie, store, address: "http://localhost:3000", key: "key-2", item: "http://localhost:3000\nrefresh-2", refreshKey: .set)
}

/// The keys that an older Rounds saved in each other's field.
@Test @MainActor func theRightPairReplacesSwappedKeys() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    magpie.keys = ["magpie": "refresh-2", "magpierefresh": "http://localhost:3000\nkey-2"]
    await store.read()
    #expect(await store.connect(address: "localhost:3000", key: "key-2", refreshKey: "refresh-2") == nil)
    expect(magpie, store, address: "http://localhost:3000", key: "key-2", item: "http://localhost:3000\nrefresh-2", refreshKey: .set)
}

@Test(arguments: [(FakeMagpie.Answer.status(403, #"{"error":{"code":"other"}}"#), "Refresh key: " + limited), (.status(200, #"{"data":[]}"#), "Refresh key: " + badReply), (.timeout, "Refresh key: " + timeout)])
@MainActor func aKeyOfAnUnknownKindIsNotSaved(answer: FakeMagpie.Answer, words: String) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.routes["kind"] = [answer]
    #expect(await store.connect(address: "localhost:3000", key: "", refreshKey: "refresh-2") == words)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: .set)
}

@Test @MainActor func aRefreshKeyIsNotSavedWithoutAReadOnlyKey() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    magpie.refused = ["read magpie"]
    #expect(await store.connect(address: "localhost:3000", key: "", refreshKey: "refresh-2") == "Could not read the magpie key from Keychain.")
    #expect(magpie.keys["magpierefresh"] == refreshItem && magpie.requests.isEmpty)
}

@Test @MainActor func eachFailedSaveKeepsAGoodConnection() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.refused = ["save magpierefresh"]
    #expect(await store.connect(address: "localhost:3000", key: "key-2", refreshKey: "refresh-2") == QuotaStore.unsavedRefresh)
    expect(magpie, store, address: "http://localhost:3000", key: "key-2", item: refreshItem, refreshKey: .set)
    #expect(await store.connect(address: "https://magpie.example", key: "key-3", refreshKey: "refresh-3") == QuotaStore.unsavedRefresh)
    expect(magpie, store, address: "https://magpie.example", key: "key-3", item: refreshItem, refreshKey: .none)
    magpie.refused = ["delete magpierefresh"]
    #expect(await store.connect(address: "https://other.example", key: "key-4", refreshKey: "") == QuotaStore.unremovedRefresh)
    expect(magpie, store, address: "https://other.example", key: "key-4", item: refreshItem, refreshKey: .none)
    magpie.refused = ["save magpie"]
    #expect(await store.connect(address: "https://last.example", key: "key-5", refreshKey: "refresh-5") == QuotaStore.unsaved)
    expect(magpie, store, address: "https://other.example", key: "key-4", item: refreshItem, refreshKey: .none)
    #expect(magpie.requests.filter { FakeMagpie.key($0) == "test-refresh" }.isEmpty)
}

@Test(arguments: [FakeMagpie.Answer.hang, .late]) @MainActor func aClosedSheetStopsTheTestOfTheKeys(answer: FakeMagpie.Answer) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store(), state = QuotaPageState()
    await store.read()
    magpie.routes["scope"] = [answer]
    state.openSheet(store.address)
    state.refreshKey = "refresh-2"
    state.connect(store)
    #expect(await waitUntil { magpie.asked == ["scope"] })
    #expect(store.change == .testing)
    state.closeSheet()
    #expect(state.refreshKey.isEmpty)
    #expect(await waitUntil { !store.isChanging })
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: .set)
    #expect(state.error == nil)
}

@Test @MainActor func aSaveThatStartedFinishesAfterTheSheetCloses() async {
    let magpie = FakeMagpie.withRefresh(), state = QuotaPageState(), isSaving = Mutex(false), gate = DispatchSemaphore(value: 0)
    let store = magpie.store(save: { item, value in
        isSaving.withLock { $0 = true }
        gate.wait()
        magpie.keys[item.account] = value
    })
    await store.read()
    state.openSheet(store.address)
    (state.key, state.refreshKey) = ("key-2", "refresh-2")
    state.connect(store)
    #expect(await waitUntil { isSaving.withLock { $0 } })
    #expect(store.change == .saving)
    state.closeSheet()
    gate.signal()
    gate.signal()
    #expect(await waitUntil { !store.isChanging })
    expect(magpie, store, address: "http://localhost:3000", key: "key-2", item: "http://localhost:3000\nrefresh-2", refreshKey: .set)
}

@Test @MainActor func aFailedDisconnectSaysWhatIsLeft() async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.refused = ["delete magpierefresh"]
    #expect(await store.disconnect() == QuotaStore.unremovedRefresh)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: refreshItem, refreshKey: .set)
    magpie.refused = ["delete magpie"]
    #expect(await store.disconnect() == QuotaStore.unremoved)
    expect(magpie, store, address: "http://localhost:3000", key: "test-key", item: nil, refreshKey: .none)
    magpie.refused = []
    #expect(await store.disconnect() == nil)
    #expect(magpie.keys.isEmpty && magpie.address == nil && store.address == nil)
}

@Test(arguments: ["scope", "refresh", "plain"], [true, false]) @MainActor func aChangeOfTheConnectionStopsTheRefresh(at route: String, connects: Bool) async {
    let magpie = FakeMagpie.withRefresh(), store = magpie.store()
    await store.read()
    magpie.routes[route] = [.hang]
    let refresh = store.refresh(.all)
    #expect(await waitUntil { magpie.asked.last == route })
    if connects {
        #expect(await store.connect(address: "https://magpie.example", key: "key-2", refreshKey: "") == nil)
    } else {
        #expect(await store.disconnect() == nil)
    }
    #expect(store.refreshing == nil)
    let count = magpie.requests.count
    magpie.routes[route] = [ok]
    await refresh?.value
    #expect(magpie.requests.count == count && store.outcome == nil && store.reply == nil && store.refreshing == nil)
}

@Test @MainActor func theUserAndTheKeysAreInNoSettingAndNoText() async throws {
    let magpie = FakeMagpie.withRefresh(after: [cards(-1, 600, 600)]), store = magpie.store()
    #expect(await store.connect(address: "https://magpie.example", key: "key-2", refreshKey: "refresh-2") == nil)
    await store.read()
    for account in try #require(store.reply).accounts { store.setHidden(account, true) }
    magpie.routes["refresh"] = [.status(500, "a+b&c d@example.com refresh-2")]
    let account = try target("claude/1", store)
    await store.refresh(account)?.value
    let outcome = try #require(store.outcome)
    let values = ["magpieAddress", "magpieHidden"].compactMap { magpie.defaults.object(forKey: $0) }.map { "\($0)" }
    #expect(values.count == 2 && magpie.defaults.count == 2)
    for text in values + [outcome.line(service: nil) { _ in false }, String(reflecting: outcome), "\(account)", String(describing: store.reply)] {
        #expect(!["example.com", "key-2", "refresh-2"].contains(where: text.contains), "\(text)")
    }
}
