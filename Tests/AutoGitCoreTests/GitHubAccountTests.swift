import Foundation
import Testing
@testable import AutoGitCore

private let ok = CommandResult(status: 0, out: "{}", err: "")
private let failed = CommandResult(status: 1, out: "", err: "HTTP 502")

@Test func findsGHInHomebrewThenHomeThenPath() {
    #expect(GitHubState.findGH(path: "/usr/bin:/opt/x/bin", home: "/h", isExecutable: { $0 == "/opt/x/bin/gh" }) == "/opt/x/bin/gh")
    #expect(GitHubState.findGH(path: "/opt/x/bin", home: "/h", isExecutable: { _ in true }) == "/opt/homebrew/bin/gh")
    // The folder that the Tickets page of Rounds searched and House Rules did not: one answer for both (GH-2).
    #expect(GitHubState.findGH(path: "/opt/x/bin", home: "/h", isExecutable: { !$0.hasPrefix("/opt/homebrew") && !$0.hasPrefix("/usr/local") }) == "/h/.local/bin/gh")
    #expect(GitHubState.findGH(path: "/usr/bin", home: "/h", isExecutable: { _ in false }) == nil)
}

@Test func missingBinaryIsNotInstalled() {
    let s = GitHubState.problem(ghPath: nil, query: nil, authStatus: nil)
    #expect(s == .notInstalled)
    #expect(s?.blocksJob == true)
}

@Test func workingQueryIsNoProblem() {
    #expect(GitHubState.problem(ghPath: "/gh", query: ok, authStatus: nil) == nil)
}

@Test func failedQueryWithFailedAuthIsNotSignedIn() {
    let auth = CommandResult(status: 1, out: "", err: "You are not logged into any GitHub hosts.")
    let s = GitHubState.problem(ghPath: "/gh", query: failed, authStatus: auth)
    #expect(s == .notSignedIn)
    #expect(s?.blocksJob == true)
}

@Test func failedQueryWithWorkingAuthShowsTheError() {
    guard case .failed(let text) = GitHubState.problem(ghPath: "/gh", query: failed, authStatus: ok) else { Issue.record(); return }
    #expect(text.contains("HTTP 502"))
    #expect(!GitHubState.failed("x").blocksJob)
}

@Test func theReasonIsOneLineWithNoReplyPage() {
    let page = CommandResult(status: 1, out: "<html>\n502 Bad Gateway</html>", err: "gh: HTTP 502\n")
    #expect(GitHubState.problem(ghPath: "/gh", query: page, authStatus: nil) == .failed("gh exited with status 1. gh: HTTP 502"))
    let twoLines = CommandResult(status: 1, out: "", err: "error connecting to api.github.com\ncheck your internet connection\n")
    #expect(GitHubState.problem(ghPath: "/gh", query: twoLines, authStatus: nil)
        == .failed("gh exited with status 1. error connecting to api.github.com check your internet connection"))
}

@Test(arguments: ["ghp_abcDEF123", "gho_abcDEF123", "github_pat_11AB_cd", "ghs_abc.abcDEF.abc-1", "Authorization: Bearer abc123", "{\"Authorization\":\"Bearer abc123\"}", "https://x/?access_token=abc123", "https://me:abc123@github.com/o/r"])
func aTokenInTheOutputIsHidden(secret: String) {
    let r = CommandResult(status: 1, out: "", err: "denied \(secret) end")
    guard case .failed(let text) = GitHubState.problem(ghPath: "/gh", query: r, authStatus: nil) else { Issue.record(); return }
    for t in [text, r.message] {
        #expect(t.contains("denied") && t.contains("***") && t.hasSuffix("end"))
        #expect(!t.contains("abc") && !t.contains("11AB"))
    }
}

@Test func aNameLikeATokenStays() {
    let err = "gh: no Repository 'acme/flight_service', branch 'fix/right_align'"
    #expect(CommandResult(status: 1, out: "", err: err).message == err)
}

@Test func aLongReasonIsCut() {
    let r = CommandResult(status: 1, out: "", err: String(repeating: "x", count: 1000))
    guard case .failed(let text) = GitHubState.problem(ghPath: "/gh", query: r, authStatus: nil) else { Issue.record(); return }
    #expect(text.count == 300 && text.hasSuffix("x…"))
}

@Test func aLineThatGitHubRepeatsShowsOneTime() {
    let limit = "Resource limits for this query exceeded."
    let r = CommandResult(status: 1, out: "", err: "gh: \(limit)\n\(limit)\nField 'nope' doesn't exist\n\(limit)\n")
    #expect(GitHubState.problem(ghPath: "/gh", query: r, authStatus: nil) == .failed("gh exited with status 1. gh: \(limit) Field 'nope' doesn't exist"))
}

/// The texts of gh 2.108.0; the reset during a reply has no `Post "https://` before it.
@Test(arguments: [
    ("gh: HTTP 502", true), ("read tcp 127.0.0.1:63278->127.0.0.1:443: read: connection reset by peer", true),
    ("unexpected EOF", true), ("unexpected end of JSON input", true), ("error connecting to api.github.com", true),
    ("Post \"https://api.github.com/graphql\": dial tcp: no such host", true),
    ("gh: Not Found (HTTP 404)", false), ("gh: Bad credentials (HTTP 401)", false), ("gh: API rate limit exceeded (HTTP 403)", false),
])
func onlyGitHubAndNetworkFailuresAreShort(err: String, short: Bool) {
    #expect(CommandResult(status: 1, out: "", err: err).isShortFailure == short)
}

@Test func failedCallsWithOtherTextsAreOneError() {
    #expect(GitHubState.isSameError("gh exited with status 1. id A", "gh exited with status 1. id B"))
    #expect(!GitHubState.isSameError("gh exited with status 1. id A", "gh not signed in"))
    #expect(!GitHubState.isSameError(nil, "gh exited with status 1. id A"))
}
