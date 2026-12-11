import Foundation
import Testing
@testable import AutoGitCore

private let ok = CommandResult(status: 0, out: "{}", err: "")
private let failed = CommandResult(status: 1, out: "", err: "HTTP 502")

@Test func findsGHInHomebrewThenPath() {
    #expect(GitHubState.findGH(path: "/usr/bin:/opt/x/bin", isExecutable: { $0 == "/opt/x/bin/gh" }) == "/opt/x/bin/gh")
    #expect(GitHubState.findGH(path: "/opt/x/bin", isExecutable: { _ in true }) == "/opt/homebrew/bin/gh")
    #expect(GitHubState.findGH(path: "/usr/bin", isExecutable: { _ in false }) == nil)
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
