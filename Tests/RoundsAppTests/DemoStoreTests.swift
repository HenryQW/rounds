import Foundation
import Testing
@testable import AutoGit

@Test func aDemoStartKeepsTheRecordOfADemoThatStillRuns() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // The parent process runs; macOS gives no process id above 99999.
    let (own, running, ended) = (Demo.store(of: getpid(), in: folder), Demo.store(of: getppid(), in: folder), Demo.store(of: 100_000, in: folder))
    for store in [own, running, ended] {
        for suffix in ["", "-wal", "-shm"] { try Data().write(to: URL(filePath: store.path + suffix)) }
    }
    Demo.removeOldStores(in: folder)
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(Set(left) == Set(["", "-wal", "-shm"].map { running.lastPathComponent + $0 }))
    #expect(Demo.store.lastPathComponent == own.lastPathComponent)
}
