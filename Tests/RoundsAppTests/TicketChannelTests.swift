import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

@Test
func gitHubIsCheckedAgainAfterAFailureAndWaitsLongerEachTime() {
    var github = Channel(), now = Date()
    // A lookup failed: offline, and the check waits.
    github.failed()
    #expect(!github.needsCheck(.offline, now: now))
    var waits: [TimeInterval] = []
    for _ in 0..<6 {
        now = github.retryAt
        #expect(github.needsCheck(.offline, now: now))
        github.checked(.offline, now: now)
        waits.append(github.retryAt.timeIntervalSinceNow.rounded())
    }
    #expect(waits == [60, 120, 240, 480, 600, 600])
    // A check that ends during a wait does not make it longer.
    let wait = github.retryAt
    github.checked(.offline, now: Date())
    #expect(github.retryAt == wait)
    // Signed in: the lookups go out now, and one that fails again waits as long as before.
    github.checked(.signedIn("user"), now: now)
    #expect(github.ready(Date()))
    #expect(!github.needsCheck(.signedIn("user"), now: Date()))
    github.failed()
    #expect(github.retryAt.timeIntervalSinceNow > 590)
    github.succeeded()
    github.failed()
    #expect(github.retryAt.timeIntervalSinceNow < 31)
}

/// A `gh` that logs its calls in `folder`. `api user` fails while `folder` has a file "down", and `auth token` always fails.
private func fakeGH(in folder: URL) throws -> String {
    let gh = folder.appending(path: "gh")
    try """
    #!/bin/sh
    cd '\(folder.path)' || exit 1
    echo "$1" >> calls
    [ "$1" = api ] && [ ! -e down ] && echo tester && exit 0
    echo failed >&2
    exit 1
    """.write(to: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    return gh.path
}

@MainActor
private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return predicate()
}

@Suite @MainActor
struct TicketStoreGitHubTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "rounds-tickets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func calls() -> [String] {
        ((try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// A lookup needs the token. When `gh` gives none but still says who is signed in, that check does not end the wait.
    @Test func aCheckThatStillSaysSignedInKeepsTheWait() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let organizations = OrganizationSettingsState(directory: folder)
        let destination = try #require(makeOrganizationDestination(
            service: "ticket-github", fields: ["endpoint": "https://api.github.com", "account": "tester"], title: "", detail: ""))
        _ = try organizations.store.update { policy in
            let id = try policy.addOrganization(name: "Team")
            try policy.assignDirectory(folder.path, to: id)
            try policy.grant(organizationID: id, service: destination.service, destinationIdentity: destination.identity)
        }
        organizations.reload()
        let session = try DesktopSession(json: JSONSerialization.data(withJSONObject: [
            "sessionId": "s", "cliSessionId": "c", "cwd": folder.path, "title": "t", "isArchived": false, "lastActivityAt": 1,
            "prs": [["prNumber": 1, "url": "https://github.com/o/r/pull/1"]],
        ] as [String: Any]))
        let row = SessionRow(session: session, status: SessionStatus(.finished, since: Date()))
        let store = TicketStore(gh: try fakeGH(in: folder), organizations: organizations)
        #expect(await waitUntil { store.githubStatus == .signedIn("tester") })
        #expect(await waitUntil { store.list([row]); return calls().filter { $0 == "api" }.count == 2 })
        for _ in 0..<50 {
            store.list([row])
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(calls() == ["api", "auth", "api"])
        #expect(!store.github.ready(Date()))
    }

    /// The check of a folder is shared only in one fetch. `auth` is the first call of a lookup.
    @Test func aRuleThatChangesCountsAtTheNextFetch() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let organizations = OrganizationSettingsState(directory: folder)
        let destination = try #require(makeOrganizationDestination(
            service: "ticket-github", fields: ["endpoint": "https://api.github.com", "account": "tester"], title: "", detail: ""))
        let session = try DesktopSession(json: JSONSerialization.data(withJSONObject: [
            "sessionId": "s", "cliSessionId": "c", "cwd": folder.path, "title": "t", "isArchived": false, "lastActivityAt": 1,
            "prs": [["prNumber": 1, "url": "https://github.com/o/r/pull/1"], ["prNumber": 2, "url": "https://github.com/o/r/pull/2"]],
        ] as [String: Any]))
        let row = SessionRow(session: session, status: SessionStatus(.finished, since: Date()))
        let store = TicketStore(gh: try fakeGH(in: folder), organizations: organizations)
        #expect(await waitUntil { store.githubStatus == .signedIn("tester") })
        for _ in 0..<20 {
            store.list([row])
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!calls().contains("auth"))
        _ = try organizations.store.update { policy in
            let id = try policy.addOrganization(name: "Team")
            try policy.assignDirectory(folder.path, to: id)
            try policy.grant(organizationID: id, service: destination.service, destinationIdentity: destination.identity)
        }
        store.list([row])
        #expect(await waitUntil { calls().contains("auth") })
    }

    @Test func offlineGitHubIsCheckedAgainAfterItsWait() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let down = folder.appending(path: "down")
        try Data().write(to: down)
        let store = TicketStore(gh: try fakeGH(in: folder), organizations: OrganizationSettingsState(directory: folder))
        #expect(await waitUntil { store.githubStatus == .offline && !store.github.ready(Date()) })
        store.list([])
        #expect(calls() == ["api"])
        try FileManager.default.removeItem(at: down)
        store.github.wait(until: .distantPast)
        store.list([])
        #expect(await waitUntil { store.githubStatus == .signedIn("tester") })
    }
}
