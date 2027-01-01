import AppKit
import AutoGit
@testable import Rounds
import RoundsCore
import RoundsUI
import SwiftUI
import TestDefaults
import Testing

private struct NotificationsForm: View {
    let model: AppModel
    let state: SettingsState
    let push: PushStore

    var body: some View { SettingsView(model: model, state: state, push: push).settings(.notifications) }
}

private let keys = ["pushStates", "pushSounds", "pushSoundNames", "pushAwayMinutes", "pushChannels"]

/// The Notifications page in a window that never shows, with a store of its own.
@MainActor private func notifications(_ settings: [String: Any] = [:], _ body: (Hosted, PushStore, SettingsState) throws -> Void) throws {
    Element.turnOn()
    for key in keys { appDefaults.set(settings[key], forKey: key) }
    defer { for key in keys { appDefaults.removeObject(forKey: key) } }
    let push = PushStore(), state = SettingsState(defaults: MemoryDefaults(), houseRules: true)
    let page = try Hosted(.autoGit) { _ in }
    defer { page.close() }
    page.show(NotificationsForm(model: AppModel(banner: nil), state: state, push: push))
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
    try notifications(["pushSounds": true, "pushSoundNames": ["needsInput": "", "failed": "", "ready": ""], "pushChannels": ["telegram"]]) { page, push, _ in
        #expect(page.texts.contains(silence))
        #expect(SettingsView.steps(push, isBlocked: false).atOnce.part.isOff)
        push.soundNames[.ready] = "Glass"
        page.settle()
        #expect(!page.texts.contains(silence))
        #expect(!SettingsView.steps(push, isBlocked: false).atOnce.part.isOff)
        // The switch says it, so there is no second line.
        push.soundNames[.ready] = ""
        push.sounds = false
        page.settle()
        #expect(!page.texts.contains(silence))
    }
    let unsent = "No message: no session state has Send. Check Send for a session state."
    try notifications(["pushChannels": ["telegram"]]) { page, push, _ in
        func away(isBlocked: Bool = false) -> RuleStep.Part { SettingsView.steps(push, isBlocked: isBlocked).away.part }
        #expect(away().role == .done && !away().isOff && away(isBlocked: true).role == .needsYou)
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        #expect(away().role == .needsYou)
        push.states = []
        page.settle()
        #expect(away().isOff && page.texts.contains(unsent))
    }
    // One service that works is enough.
    try notifications(["pushChannels": ["bark", "telegram"]]) { _, push, _ in
        push.sent(.telegram, failure: "Telegram did not accept the last message.")
        #expect(SettingsView.steps(push, isBlocked: false).away.part.role == .done)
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
