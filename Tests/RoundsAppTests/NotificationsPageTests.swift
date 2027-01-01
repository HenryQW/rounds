import AppKit
import AutoGit
@testable import Rounds
@testable import RoundsCore
import RoundsUI
import SwiftUI
import TestDefaults
import Testing

private struct NotificationsForm: View {
    let model: AppModel
    let state: SettingsState
    let push: PushStore
    let organizations: OrganizationSettingsState

    var body: some View { SettingsView(model: model, state: state, push: push, organizations: organizations).settings(.notifications) }
}

private let keys = ["pushStates", "pushSounds", "pushSoundNames", "pushAwayMinutes", "pushChannels"]

/// Organization rules in a folder of their own: one organization with a project, which allows both services.
@MainActor private func rules(project: Bool = true, allowed: [PushChannel] = PushChannel.allCases) throws -> (state: OrganizationSettingsState, folder: URL) {
    let folder = URL(filePath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder.appending(path: "atlas"), withIntermediateDirectories: true)
    let state = OrganizationSettingsState(directory: folder)
    try state.store.update {
        let id = try $0.addOrganization(name: "Example Labs")
        if project { try $0.addRule(organizationID: id, match: .directory(folder.appending(path: "atlas").path)) }
        for channel in allowed { try $0.grant(organizationID: id, service: "push-\(channel.rawValue)", destinationIdentity: "sample") }
    }
    state.reload()
    return (state, folder)
}

/// The Notifications page in a window that never shows, with a store of its own.
@MainActor private func notifications(_ settings: [String: Any] = [:], _ organizations: OrganizationSettingsState? = nil, _ body: (Hosted, PushStore, SettingsState) throws -> Void) throws {
    Element.turnOn()
    for key in keys { appDefaults.set(settings[key], forKey: key) }
    defer { for key in keys { appDefaults.removeObject(forKey: key) } }
    let own = try rules()
    defer { try? FileManager.default.removeItem(at: own.folder) }
    let push = PushStore(), state = SettingsState(defaults: MemoryDefaults(), houseRules: true)
    let page = try Hosted(.autoGit) { _ in }
    defer { page.close() }
    page.show(NotificationsForm(model: AppModel(banner: nil), state: state, push: push, organizations: organizations ?? own.state))
    try body(page, push, state)
}

@MainActor private func control(_ page: Hosted, _ label: String) throws -> Element {
    try #require(page.elements.first { $0.label == label && !$0.role.isEmpty }, "\(label)")
}

@MainActor @Test func eachStateShowsOneTimeWithItsSoundAndItsMessage() throws {
    try notifications(["pushSounds": true, "pushSoundNames": ["ready": ""]]) { page, push, _ in
        #expect(try control(page, "Sound for Needs input").text == "Submarine")
        #expect(try control(page, "Play the sound for Failed").isEnabled)
        // None has nothing to play.
        #expect(try !control(page, "Play the sound for Ready").isEnabled)
        try control(page, "Send a message for Failed").press()
        page.settle()
        #expect(push.states == [.needsInput, .ready])
        // The names of the sounds start on one line.
        let edges = try ["Needs input", "Failed", "Ready"].map { try control(page, "Sound for \($0)").frame.minX }
        #expect(Set(edges).count == 1, "\(edges)")
        try page.toggle("Play sounds")
        #expect(!push.sounds)
        #expect(try !control(page, "Sound for Failed").isEnabled && !control(page, "Play the sound for Failed").isEnabled)
    }
}

@MainActor @Test func withNoServiceThePageSaysThatNoMessageGoesOut() throws {
    let none = "No message: no service is connected. Connect Telegram or Bark."
    try notifications { page, push, state in
        #expect(page.texts.contains(none))
        // The choice of the states stays open before a service is connected.
        #expect(try control(page, "Send a message for Ready").isEnabled)
        try control(page, "Connect Bark…").press()
        #expect(state.pushSheet == .bark)
    }
    try notifications(["pushChannels": ["telegram"]]) { page, _, _ in
        #expect(!page.texts.contains(none))
        #expect(page.texts.contains("Telegram: Connected") && page.texts.contains("Connect Bark…"))
    }
}

@MainActor @Test func aFailedMessageShowsItsTextAndTheMenuThatFixesIt() throws {
    try notifications(["pushChannels": ["telegram"]]) { page, push, _ in
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        page.settle()
        #expect(page.texts.contains("Telegram: Send failed") && page.texts.contains("Telegram did not accept the last message."))
        push.sent(.telegram, failure: nil)
        page.settle()
        #expect(page.texts.contains("Telegram: Connected") && !page.texts.contains("Telegram did not accept the last message."))
    }
}

/// The sign of a step and the code that plays or sends agree: green only when something can come.
@MainActor @Test func aStepIsGreenOnlyWhenItWorks() throws {
    let silence = "No sound: each sound is None. Choose a sound for a session state."
    let (open, folder) = try rules()
    defer { try? FileManager.default.removeItem(at: folder) }
    try notifications(["pushSounds": true, "pushSoundNames": ["needsInput": "", "failed": "", "ready": ""], "pushChannels": ["telegram"]]) { page, push, _ in
        #expect(page.texts.contains(silence))
        #expect(SettingsView.steps(push, open).atOnce.part.isOff)
        push.soundNames[.ready] = "Glass"
        page.settle()
        #expect(!page.texts.contains(silence))
        #expect(!SettingsView.steps(push, open).atOnce.part.isOff)
        // The switch says it, so there is no second line.
        push.soundNames[.ready] = ""
        push.sounds = false
        page.settle()
        #expect(!page.texts.contains(silence))
    }
    let unsent = "No message: no session state has Send. Check Send for a session state."
    try notifications(["pushChannels": ["telegram"]]) { page, push, _ in
        func away() -> RuleStep.Part { SettingsView.steps(push, open).away.part }
        #expect(away().role == .done && !away().isOff)
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        #expect(away().role == .needsYou)
        push.states = []
        page.settle()
        #expect(away().isOff && page.texts.contains(unsent))
    }
    // One service that works is enough.
    try notifications(["pushChannels": ["bark", "telegram"]]) { _, push, _ in
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        #expect(SettingsView.steps(push, open).away.part.role == .done)
    }
}

/// Away and the row of the service say the same, for each reason that stops all messages.
@MainActor @Test func awayIsOrangeWhileTheOrganizationRulesStopEachMessage() throws {
    func check(_ organizations: OrganizationSettingsState, _ text: String, _ channels: [String] = ["telegram"], works: Bool = false) throws {
        try notifications(["pushChannels": channels], organizations) { page, push, _ in
            #expect(SettingsView.steps(push, organizations).away.part.role == (works ? .done : .needsYou), "\(text)")
            #expect(page.texts.contains { $0.hasSuffix(": Blocked") } && page.texts.contains { $0.contains(text) }, "\(text): \(page.texts)")
            if works { #expect(page.texts.contains("Bark: Connected")) }
        }
    }
    let closed = "No organization with a project allows Telegram, so no message goes out. Change it in Organizations."
    for (project, allowed) in [(true, [PushChannel]()), (false, PushChannel.allCases)] {
        let (state, folder) = try rules(project: project, allowed: allowed)
        defer { try? FileManager.default.removeItem(at: folder) }
        try check(state, closed)
    }
    let (state, folder) = try rules(allowed: [.bark])
    defer { try? FileManager.default.removeItem(at: folder) }
    try check(state, closed, ["telegram", "bark"], works: true)

    // The only folder with a rule becomes a worktree: of a repository in Keep local, then of one that has a rule too.
    let atlas = folder.appending(path: "atlas"), link = folder.appending(path: "notes/.git/worktrees/atlas")
    try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
    try "gitdir: \(link.path)\n".write(to: atlas.appending(path: ".git"), atomically: true, encoding: .utf8)
    try "\(atlas.path)/.git\n".write(to: link.appending(path: "gitdir"), atomically: true, encoding: .utf8)
    try check(state, closed.replacing("Telegram", with: "Bark"), ["bark"])
    #expect(state.policy.grouped([atlas.path]) == [nil: [atlas.path]])
    let id = try #require(state.policy.organizations.first?.id)
    #expect(OrganizationSends(state.policy, id, destinations: []).sends, "a repository of its own in the worktree can send")
    try state.store.update { try $0.addRule(organizationID: id, match: .directory(folder.appending(path: "notes").path)) }
    state.reload()
    #expect(state.allows(.bark, destinations: []))
    try state.store.update { try $0.removeRule(organizationID: id, match: .directory(folder.appending(path: "notes").path)) }
    state.reload()
    // Rounds cannot prove its repository.
    try FileManager.default.removeItem(at: link)
    try check(state, closed.replacing("Telegram", with: "Bark"), ["bark"])
    try FileManager.default.removeItem(at: atlas.appending(path: ".git"))

    // The first state holds the rules, so this one is another Rounds.
    try check(OrganizationSettingsState(directory: folder), "Another Rounds instance manages organization permissions.")
    // An error of an edit is not a block.
    state.error = "The folder is in the list."
    try notifications(["pushChannels": ["bark"]], state) { page, push, _ in
        #expect(SettingsView.steps(push, state).away.part.role == .done && page.texts.contains("Bark: Connected"))
    }
    try Data("{".utf8).write(to: state.store.url)
    state.reload()
    try check(state, "Could not read organization rules")
    let (broken, other) = try rules()
    defer { try? FileManager.default.removeItem(at: other) }
    try FileManager.default.removeItem(at: other.appending(path: "atlas"))
    try check(broken, "All projects stay local")
}

/// Once the values are read, only the permission for the current destination counts.
@MainActor @Test func thePermissionOfAnOldDestinationLetsNoMessageOut() async throws {
    appDefaults.set(["telegram"], forKey: "pushChannels")
    defer { appDefaults.removeObject(forKey: "pushChannels") }
    let (state, folder) = try rules()
    defer { try? FileManager.default.removeItem(at: folder) }
    let push = PushStore()
    push.readValues = { _ in ["token": "1:sample", "chat": "1"] }
    #expect(SettingsView.problem(.telegram, push, state) == nil)
    push.prepareOrganizationDestinations()
    for _ in 0..<500 where push.organizationDestinations.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(SettingsView.problem(.telegram, push, state)?.word == "Blocked")
    let now = try #require(push.organizationDestinations.first)
    try state.store.update { try $0.grant(organizationID: $0.organizations[0].id, service: now.service, destinationIdentity: now.identity) }
    state.reload()
    #expect(SettingsView.problem(.telegram, push, state) == nil)
}

/// The values work until Rounds quits, so messages still go out.
@MainActor @Test func valuesThatAreNotSavedDoNotStopAway() throws {
    let (state, folder) = try rules()
    defer { try? FileManager.default.removeItem(at: folder) }
    try notifications(["pushChannels": ["telegram"]], state) { page, push, _ in
        push.saved(.telegram, revision: nil, ok: false)
        page.settle()
        #expect(SettingsView.steps(push, state).away.part.role == .done)
        #expect(page.texts.contains("Telegram: Not saved") && page.texts.contains(PushStore.unsaved))
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        #expect(SettingsView.steps(push, state).away.part.role == .needsYou)
    }
}

@MainActor @Test func theMinutesStayFromZeroToSixty() throws {
    try notifications { page, push, _ in
        let field = try page.plainField("Minutes away")
        for (typed, saved) in [("90", 60), ("5", 5)] {
            page.window.makeFirstResponder(field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(typed, replacementRange: editor.selectedRange())
            try page.key(#selector(NSResponder.insertNewline(_:)))
            #expect(push.awayMinutes == saved)
        }
    }
}

@MainActor @Test(arguments: [370.0, 730]) func eachNotificationControlHasItsNameInReadingOrderAndIsInTheWindow(_ width: Double) throws {
    try notifications(["pushChannels": ["telegram"], "pushSounds": true]) { page, _, _ in
        page.window.setContentSize(NSSize(width: width, height: 900))
        page.settle()
        let controls = page.elements.filter { ["AXCheckBox", "AXPopUpButton", "AXButton", "AXMenuButton", "AXTextField", "AXIncrementor"].contains($0.role) && !$0.label.isEmpty }
        let states = ["Needs input", "Failed", "Ready"].flatMap { ["Sound for \($0)", "Play the sound for \($0)", "Send a message for \($0)"] }
        #expect(Array(controls.map(\.label).prefix(14)) == states + ["Play sounds", "Minutes away", "Minutes away", "Telegram: Connected", "Connect Bark…"])
        let frame = page.window.convertToScreen(page.window.contentView!.frame)
        for control in controls { #expect(control.frame.minX >= frame.minX && control.frame.maxX <= frame.maxX, "\(control.label)") }
    }
}

/// The page has a rule, so its card grows to 960 pt (`PageWidthTests` has the pages of House Rules).
@MainActor @Test func theCardOfTheNotificationsPageGrowsWithTheWindow() throws {
    UserDefaults.standard.set(true, forKey: AutoGitFeature.enabledKey)
    defer { UserDefaults.standard.removeObject(forKey: AutoGitFeature.enabledKey) }
    try notifications { page, _, _ in
        page.window.setContentSize(NSSize(width: 1470, height: 480))
        page.settle()
        let right = try #require(page.views.filter { $0 is NSSwitch }.map { $0.convert($0.bounds, to: nil).maxX }.max())
        #expect(abs(right - (20 + 960 - 10)) < 1.5, "\(right)")
    }
}
