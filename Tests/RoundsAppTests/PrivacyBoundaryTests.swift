import Foundation
import Testing
@testable import RoundsCore
@testable import Rounds

@MainActor
private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !predicate(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return predicate()
}

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "rounds-app-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test
@MainActor
func pushChannelWithMissingValuesIsNotReady() async {
    appDefaults.set([PushChannel.telegram.rawValue], forKey: "pushChannels")
    defer { appDefaults.removeObject(forKey: "pushChannels") }
    let store = PushStore()
    store.readValues = { _ in nil }
    store.prepareOrganizationDestinations()
    #expect(await waitUntil { store.status(of: .telegram) != .ready })
    #expect(store.status(of: .telegram) == .failed(PushStore.unreadable))
}

@Test
@MainActor
func sendResultsKeepTheKeychainSaveFailure() {
    appDefaults.set([PushChannel.telegram.rawValue], forKey: "pushChannels")
    defer { appDefaults.removeObject(forKey: "pushChannels") }
    let store = PushStore()
    store.saved(.telegram, revision: nil, ok: false)
    store.sent(.telegram, failure: nil)
    #expect(store.status(of: .telegram) == .failed(PushStore.unsaved))
    store.sent(.telegram, failure: "Network error")
    #expect(store.status(of: .telegram) == .failed(PushStore.unsaved + " Network error"))
    store.sent(.telegram, failure: nil)
    store.saved(.telegram, revision: nil, ok: true)
    #expect(store.status(of: .telegram) == .ready)
}

/// The tests run without the Keychain service. The item is not one of Rounds, so a direct call never reaches a real item.
@Test
func withoutTheServiceThereIsNoKeychainItem() throws {
    let item = KeychainItem(service: "com.henryqw.rounds.test-no-service", account: "dummy")
    #expect(try item.read() == nil)
    #expect(throws: KeychainItem.StatusError.self) { try item.save(Data("dummy".utf8)) }
    #expect(throws: KeychainItem.StatusError.self) { try item.delete() }
}

@Test
func versionOfACommandThatHangsIsEmptyAfterTheTimeout() async throws {
    let base = try tempFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let script = base.appending(path: "hang")
    try "#!/bin/sh\nexec sleep 10\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let start = ContinuousClock.now
    #expect(await SettingsView.version(of: script.path, timeout: .milliseconds(200)) == "")
    #expect(ContinuousClock.now - start < .seconds(3))
    #expect(await SettingsView.version(of: base.appending(path: "missing").path) == "not found")
}

@Test
func linearBatchNeedsAGrant() throws {
    let base = try tempFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let project = base.appending(path: "project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let store = OrganizationPolicyStore(url: base.appending(path: "policy.json"))
    var organization = UUID()
    try store.update { policy in
        organization = try policy.addOrganization(name: "Team")
        try policy.addRule(organizationID: organization, match: .directory(project.path))
    }
    let destination = try #require(makeOrganizationDestination(service: "ticket-linear", fields: ["key": "test"],
                                                                title: "Linear", detail: "test"))
    let lookup = Lookup.branch("feature")
    #expect(linearBatch([lookup], folders: [lookup: [project.path]], policy: try store.load(), destination: destination).isEmpty)
    try store.update { try $0.grant(organizationID: organization, service: destination.service, destinationIdentity: destination.identity) }
    #expect(linearBatch([lookup], folders: [lookup: [project.path]], policy: try store.load(), destination: destination) == [lookup])
}

/// A gone or replaced folder of one rule keeps all projects local (2.7.1), so the settings name that folder.
@Test
@MainActor
func aBrokenFolderRuleIsNamed() throws {
    let base = try tempFolder()
    defer { try? FileManager.default.removeItem(at: base) }
    let folders = ["one", "two"].map { base.appending(path: $0) }
    let state = OrganizationSettingsState(directory: base)
    _ = try state.store.update { policy in
        let id = try policy.addOrganization(name: "Team")
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try policy.addRule(organizationID: id, match: .directory(folder.path))
        }
    }
    state.reload()
    let id = try #require(state.policy.organizations.first?.id)
    #expect(state.brokenRules == nil)
    try FileManager.default.removeItem(at: folders[0])
    #expect(try #require(state.brokenRules).contains(folders[0].path))
    #expect(!(try #require(state.brokenRules).contains(folders[1].path)))
    // Made again: another folder at the same path. The other project stays local too.
    try FileManager.default.createDirectory(at: folders[0], withIntermediateDirectories: true)
    #expect(try #require(state.brokenRules).contains(folders[0].path))
    #expect(state.policy.classify(sessionDirectory: folders[1].path, gitRemote: .unknown) == .localOnly(.invalidRule))
    // The step that the message gives.
    state.assign(folders[0].path, to: id)
    #expect(state.brokenRules == nil && state.error == nil)
    for folder in folders { #expect(state.policy.classify(sessionDirectory: folder.path, gitRemote: .unknown) == .classified(organizationID: id.uuidString)) }
}
