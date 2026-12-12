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
