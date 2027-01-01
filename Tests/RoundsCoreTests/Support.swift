import Foundation
import Testing

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "rounds-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The files that `git worktree add` writes: the `.git` file of the worktree, and its Git folder with a link back.
func linkWorktree(_ worktree: URL, gitFolder: URL) throws {
    for dir in [worktree, gitFolder] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    try "gitdir: \(gitFolder.path)\n".write(to: worktree.appending(path: ".git"), atomically: true, encoding: .utf8)
    try "\(worktree.path)/.git\n".write(to: gitFolder.appending(path: "gitdir"), atomically: true, encoding: .utf8)
    try "../..\n".write(to: gitFolder.appending(path: "commondir"), atomically: true, encoding: .utf8)
}

import Synchronization
typealias Locked<T: Sendable> = Mutex<T>
