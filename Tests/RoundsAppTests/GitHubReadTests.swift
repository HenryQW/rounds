import AutoGitCore
import Foundation
import Testing
@testable import AutoGit

/// A gh that writes each call to a file. `script` sees the number of the call as `$n`.
private struct FakeGH {
    let folder = FileManager.default.temporaryDirectory.appending(path: "fake-gh-\(UUID().uuidString)")
    var path: String { folder.appending(path: "gh").path }

    init(_ script: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"$*\" >> '\(folder.path)/calls'\nn=$(($(wc -l < '\(folder.path)/calls')))\n\(script)\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    var calls: [String] {
        get throws { try String(contentsOf: folder.appending(path: "calls"), encoding: .utf8).split(separator: "\n").map(String.init) }
    }

    /// The text that a failed read gives to the log line and the record.
    func failure() async -> String? {
        do {
            _ = try await GitHub.read(path, ["api", "graphql"], waits: [.zero, .zero])
            return nil
        } catch let p as GitHub.Problem {
            return GitHub.Fetch(state: p.state).failure
        } catch { return "not a Problem: \(error)" }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aShortFailureThatEndsDoesNotFailTheRead() async throws {
    let gh = try FakeGH("[ $n -lt 3 ] && { echo 'gh: HTTP 502' >&2; exit 1; }; echo '{}'")
    defer { gh.remove() }
    #expect(await gh.failure() == nil)
    #expect(try gh.calls == ["api graphql", "api graphql", "api graphql"])
}

@Test func aShortFailureThatStaysGivesItsReason() async throws {
    let gh = try FakeGH("echo 'Post \"https://api.github.com/graphql\": dial tcp: no such host' >&2; exit 1")
    defer { gh.remove() }
    #expect(await gh.failure() == "gh exited with status 1. Post \"https://api.github.com/graphql\": dial tcp: no such host")
    #expect(try gh.calls == ["api graphql", "api graphql", "api graphql"])
}

@Test func aLastingErrorIsNotTriedAgain() async throws {
    let gh = try FakeGH("[ \"$1\" = auth ] && exit 0; echo '{\"errors\":[]}'; echo \"gh: Field 'nope' doesn't exist\" >&2; exit 1")
    defer { gh.remove() }
    #expect(await gh.failure() == "gh exited with status 1. gh: Field 'nope' doesn't exist")
    #expect(try gh.calls == ["api graphql", "auth status"])
}

@Test func aSignedOutGHIsNotTriedAgain() async throws {
    let gh = try FakeGH("echo 'gh: Bad credentials (HTTP 401)' >&2; exit 1")
    defer { gh.remove() }
    #expect(await gh.failure() == "gh not signed in")
    #expect(try gh.calls == ["api graphql", "auth status"])
}

@MainActor @Test func aWriteIsNeverTriedAgain() async throws {
    let gh = try FakeGH("echo 'gh: HTTP 502' >&2; exit 1")
    defer { gh.remove() }
    // On only for the synchronous start of the write: the shared model of another test would open the user's record.
    UserDefaults.standard.set(true, forKey: AutoGitFeature.enabledKey)
    let write = Task.immediate { await GitHub.write(gh.path, ["pr", "merge", "1"]) }
    UserDefaults.standard.removeObject(forKey: AutoGitFeature.enabledKey)
    #expect(await write.value == "status 1: gh: HTTP 502")
    #expect(try gh.calls == ["pr merge 1"])
}
