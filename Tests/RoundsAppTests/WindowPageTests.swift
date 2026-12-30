import AutoGit
import Foundation
import Testing
@testable import Rounds

private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let name = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())").path
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}

@Test func theFirstPageIsMyPRsOrGeneralWithHouseRulesOff() {
    for name in [nil, "no-such-page"] {
        #expect(SettingsPage.saved(name, houseRules: true) == .myPRs)
        #expect(SettingsPage.saved(name, houseRules: false) == .general)
    }
    #expect(SettingsPage.saved("history", houseRules: true) == .history)
}

@Test func withHouseRulesOffAPageThatTheSidebarDoesNotHaveMoves() {
    #expect(SettingsPage.saved("activity", houseRules: false) == .general)
    #expect(SettingsPage.saved("auto-merge", houseRules: false) == .autoGit)
    for page in SettingsPage.allCases {
        let sidebar = [.quota] + SettingsPage.rounds + SettingsPage.autoGit(on: false)
        #expect(sidebar.contains(page.shown(houseRules: false)))
        #expect(page.shown(houseRules: true) == page)
    }
}

@Test func settingsOpensTheLastSettingsPage() {
    #expect(SettingsPage.savedSettings(nil, houseRules: true) == .general)
    #expect(SettingsPage.savedSettings("merged", houseRules: true) == .general)
    #expect(SettingsPage.savedSettings("workflow", houseRules: true) == .workflow)
    #expect(SettingsPage.savedSettings("workflow", houseRules: false) == .autoGit)
}

@MainActor @Test func theLastPagesComeBackAfterARestart() {
    withDefaults { defaults in
        let state = SettingsState(defaults: defaults, houseRules: true)
        state.page = .tickets
        state.page = .merged
        #expect(state.lastSettingsPage == .tickets)
        let restarted = SettingsState(defaults: defaults, houseRules: true)
        #expect(restarted.page == .merged)
        #expect(restarted.lastSettingsPage == .tickets)
    }
}

@MainActor @Test func aiQuotaIsAPageWithHouseRulesOffAndNotASettingsPage() {
    withDefaults { defaults in
        let state = SettingsState(defaults: defaults, houseRules: false)
        state.isOpen = true
        state.page = .tickets
        state.page = .quota
        #expect(!state.holdsSessionWindow)
        let restarted = SettingsState(defaults: defaults, houseRules: false)
        #expect(restarted.page == .quota && restarted.lastSettingsPage == .tickets)
        #expect(SettingsPage.savedSettings("ai-quota", houseRules: true) == .general)
    }
}

@MainActor @Test func theSessionWindowStaysOpenOnlyWhileASettingsPageShows() {
    withDefaults { defaults in
        let state = SettingsState(defaults: defaults, houseRules: true)
        state.page = .pill
        #expect(!state.holdsSessionWindow)
        state.isOpen = true
        #expect(state.holdsSessionWindow)
        state.page = .myPRs
        #expect(!state.holdsSessionWindow)
    }
}

@MainActor @Test func eachPageChangeStopsTheRecorderAndClearsTypedSecrets() {
    withDefaults { defaults in
        let state = SettingsState(defaults: defaults, houseRules: true)
        for next in [SettingsPage.notifications, .autoMerge, .myPRs] {
            state.page = .tickets
            (state.linearKey, state.linearSheet, state.pushValues) = ("typed", true, ["token": "typed"])
            state.quota.openSheet(nil)
            state.quota.key = "typed"
            state.recorder.recording = true
            state.page = next
            #expect(state.linearKey.isEmpty && !state.linearSheet && state.pushValues.isEmpty && !state.recorder.recording, "\(next)")
            #expect(state.quota.key.isEmpty && !state.quota.sheet, "\(next)")
        }
    }
}

@Test func eachHouseRulesPageHasAPageInTheWindow() {
    for page in Page.allCases { #expect(SettingsPage(rawValue: page.rawValue)?.title == page.title) }
    for page in AutoGitSettingsPage.allCases { #expect(SettingsPage(rawValue: page.rawValue)?.title == page.title) }
}
