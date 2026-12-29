import Testing
@testable import AutoGitCore

@Test func startTextNamesTheAuthorsTheBasesAndTheInterval() {
    var c = ConfigFields()
    c.approve.authors = ["bob", "carol", "dave"]
    c.merge.enabled = true
    c.intervalMinutes = 15
    #expect(StartPlan.text(c) == "Approves open PRs from bob, carol and dave. Merges your PRs into dev and develop. A pass runs now, then every 15 min.")
}

@Test func startTextSaysWhenAFunctionDoesNothing() {
    // The defaults: approve is on with no author, merge is off.
    #expect(StartPlan.text(ConfigFields()) == "Auto Review has no authors, so it approves nothing. Auto Merge is off, so it merges nothing. A pass runs now, then every 10 min.")
    var c = ConfigFields()
    c.approve.enabled = false
    c.approve.authors = ["bob"]
    c.merge.enabled = true
    c.merge.bases = []
    #expect(StartPlan.text(c) == "Auto Review is off, so it approves nothing. Auto Merge has no base branch, so it merges nothing. A pass runs now, then every 10 min.")
}

@Test func startTextNamesTheReviewer() {
    var c = ConfigFields()
    c.approve.authors = ["bob"]
    c.approve.reviewer = "bot:Checker"
    #expect(StartPlan.text(c) == "Asks bot:Checker to review open PRs from bob. Auto Merge is off, so it merges nothing. A pass runs now, then every 10 min.")
}

@Test func startSaysThatABotIsNeeded() {
    var c = ConfigFields()
    c.approve.authors = ["bob"]
    c.approve.reviewer = ApproveSettings.noBot
    #expect(StartPlan.text(c) == "Auto Review has no bot, so it approves nothing and asks nobody. Auto Merge is off, so it merges nothing. A pass runs now, then every 10 min.")
}

@Test func startTextOmitsPausedStagingFromTheMergeBases() {
    var c = ConfigFields()
    c.merge.enabled = true
    c.merge.bases = ["dev", "staging"]
    c.merge.stagingPaused = true
    #expect(StartPlan.text(c).contains("Merges your PRs into dev. Staging automatic merges are paused."))
    c.merge.bases = ["staging"]
    #expect(StartPlan.text(c).contains("Auto Merge merges nothing. Staging automatic merges are paused."))
}

@Test func startTextNamesTheAuthorsOnRequest() {
    var c = ConfigFields()
    c.approve.reviewer = "bot:Checker"
    c.approve.requestAuthors = ["carol"]
    #expect(StartPlan.text(c).hasPrefix("Asks bot:Checker to review PRs from carol when someone asks you for a review. Auto Merge"))
    c.approve.authors = ["bob"]
    #expect(StartPlan.text(c).hasPrefix("Asks bot:Checker to review open PRs from bob, and PRs from carol when someone asks you for a review. Auto Merge"))
    c.approve.reviewer = ""
    #expect(StartPlan.text(c).hasPrefix("Approves open PRs from bob. Auto Merge"))
    c.approve.authors = []
    #expect(StartPlan.text(c).hasPrefix("Auto Review has no authors, so it approves nothing."))
    c.approve.reviewer = ApproveSettings.noBot
    #expect(StartPlan.text(c).hasPrefix("Auto Review has no bot, so it approves nothing and asks nobody."))
}
