import Foundation
import Testing
@testable import AutoGitCore

@Test func orderIsTitleBranchBodyWithoutDuplicates() {
    let keys = LinearKeys.extract(title: "fix(ABC-3226): ignore stages", branch: "henry/abc-3226-x",
                                  body: "Also XYZ-12 and ABC-3226. Relates to OPS-1466.")
    #expect(keys == ["ABC-3226", "XYZ-12", "OPS-1466"])
}

@Test func atMostThree() {
    #expect(LinearKeys.extract(title: "", branch: "", body: "A1-1 BB-2 CC-3 DD-4") == ["A1-1", "BB-2", "CC-3"])
}

@Test func branchIsCaseInsensitiveButTitleAndBodyAreNot() {
    #expect(LinearKeys.extract(title: "abc-1 fix", branch: "feature/abc-1533-collapsible-text", body: "abc-2") == ["ABC-1533"])
}

@Test func denyListAndWordBoundaries() {
    let body = "Encode as UTF-8, hash with SHA-256, dates in ISO-8601. Not XABC-1x or ABC-12a. Real: ABC-7."
    #expect(LinearKeys.extract(title: "", branch: "", body: body) == ["ABC-7"])
}

@Test func onlyLinearURLsCount() {
    let body = "CI https://github.com/o/r/actions/runs/ABC-123 and https://linear.app/acme/issue/ABC-9/title"
    #expect(LinearKeys.extract(title: "", branch: "", body: body) == ["ABC-9"])
}

@Test func teamFilterLimitsKeys() {
    #expect(LinearKeys.extract(title: "ABC-1 XYZ-2", branch: "", body: "OPS-3", teamKeys: ["xyz", "OPS"]) == ["XYZ-2", "OPS-3"])
}

@Test func linkUsesWorkspace() {
    #expect(LinearKeys.url(for: "ABC-1", workspace: "acme")?.absoluteString == "https://linear.app/acme/issue/ABC-1")
    #expect(LinearKeys.url(for: "ABC-1", workspace: "") == nil)
}

/// The connected Linear key names the workspace; the saved one counts only with no connected key (SET-9).
@Test func connectedWorkspaceWinsOverTheSavedOne() {
    #expect(LinearKeys.workspace(connected: "acme", saved: "old") == "acme")
    #expect(LinearKeys.workspace(connected: nil, saved: "old") == "old")
    #expect(LinearKeys.workspace(connected: "", saved: "old") == "old")
    #expect(LinearKeys.workspace(connected: nil, saved: "") == "")
}

@Test func configReadsLinearKeysAndDefaults() throws {
    let f = try ConfigDocument(data: Data(#"{"authors": [], "linear_team_keys": ["abc"]}"#.utf8)).fields
    #expect(f.linearWorkspace == "")
    #expect(try Validation.validate(f).linearWorkspace == "")
    #expect(try Validation.validate(f).linearTeamKeys == ["ABC"])
    var bad = f
    bad.linearWorkspace = "Acme Inc"
    #expect(throws: ConfigError.invalidWorkspace("Acme Inc")) { try Validation.validate(bad) }
}
