import AutoGit
import Foundation
import TestDefaults
import Testing
@testable import Rounds

private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    try body(MemoryDefaults())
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
        #expect(PageRow.shown(houseRules: false).flatMap { $0.tabs(houseRules: false) }.contains(page.shown(houseRules: false)))
        #expect(page.shown(houseRules: true) == page)
    }
}

/// The names that Rounds saved before the sidebar had tabs.
@Test(arguments: [
    ("my-prs", "Pull Requests", "My PRs"), ("activity", "Pull Requests", "Activity"), ("merged", "Pull Requests", "Merged"),
    ("ai-quota", "AI Agents", "AI Quota"), ("agents", "AI Agents", "Sources"), ("organizations", "AI Agents", "Organizations"),
    ("history", "AI Agents", "History"),
    ("auto-approve", "Automation", "Auto Review"), ("auto-merge", "Automation", "Auto Merge"), ("workflow", "Automation", "Workflow"),
    ("house-rules", "Automation", "Schedule"),
    ("notifications", "Notifications", "Notifications"), ("tickets", "Tickets", "Tickets"),
    ("keep-awake", "This Mac", "Keep Awake"), ("dark-screens", "This Mac", "Dark Screens"),
    ("general", "General", "App"), ("pill", "General", "Pill"), ("filters", "General", "Filters"), ("keys", "General", "Keys"),
])
func aSavedPageOpensItsRowAndTab(saved: String, row: String, tab: String) {
    let page = SettingsPage.saved(saved, houseRules: true)
    #expect(page.rawValue == saved && page.row.title == row && page.title == tab)
}

/// The order that the owner chose (D88), written out: a row opens its first tab.
@Test func theRowsAndTabsHaveTheOrderThatTheOwnerChose() {
    let rows = PageRow.shown(houseRules: true).map { row in row.title + ": " + row.tabs(houseRules: true).map(\.title).joined(separator: ", ") }
    #expect(rows == [
        "Pull Requests: My PRs, Activity, Merged",
        "AI Agents: AI Quota, Sources, Organizations, History",
        "Automation: Auto Review, Auto Merge, Workflow, Schedule",
        "Notifications: Notifications",
        "Tickets: Tickets",
        "This Mac: Keep Awake, Dark Screens",
        "General: App, Pill, Filters, Keys",
    ])
}

@Test func eachPageIsInOneRow() {
    let pages = PageRow.all.flatMap(\.pages)
    #expect(pages.count == SettingsPage.allCases.count && Set(pages) == Set(SettingsPage.allCases))
}

@Test func withHouseRulesOffTheListsGoAndAutomationHasOnlySchedule() {
    let rows = PageRow.shown(houseRules: false)
    #expect(rows.map(\.title) == ["AI Agents", "Automation", "Notifications", "Tickets", "This Mac", "General"])
    #expect(SettingsPage.autoApprove.row.tabs(houseRules: false) == [.autoGit])
    // A click opens the first tab that shows.
    for row in rows { #expect(row.id.shown(houseRules: false) == row.tabs(houseRules: false).first) }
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
