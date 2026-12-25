import Foundation
import Testing
@testable import RoundsCore

private func write(_ dir: URL, _ name: String, _ text: String) throws { try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8) }
private func names(_ dir: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) }

@Test func deletesUnknownKeepsLive() throws {
    let dir = try tempDir()
    try write(dir, "live", "1\tStop\t\t\t\n")
    try write(dir, "gone", "1\tStop\t\t\t\n")
    pruneStateFiles(dir: dir, liveIds: ["live"])
    #expect(names(dir) == ["live"])
}

@Test func unknownLiveSetDeletesNothing() throws {
    let dir = try tempDir()
    try write(dir, "a", "1\tStop\t\t\t\n")
    pruneStateFiles(dir: dir, liveIds: nil)
    #expect(names(dir) == ["a"])
}

@Test func shrinksLargeFileToLastLines() throws {
    let dir = try tempDir()
    var text = "100\tStop\t\t2\t*/5 * * * *\n"
    for i in 0..<3000 { text += "\(200 + i)\tPreToolUse\tBash\t\t\n" }
    try write(dir, "s", text)
    pruneStateFiles(dir: dir, liveIds: nil, maxBytes: 1024)
    let kept = try String(contentsOf: dir.appending(path: "s"), encoding: .utf8)
    // The newest 64 lines, as they were: a permission request that waits stays with its rule.
    #expect(kept == (2936..<3000).map { "\(200 + $0)\tPreToolUse\tBash\t\t\n" }.joined())
    #expect(HookState.parse(kept)?.last.at == Date(timeIntervalSince1970: 3.199))
}

@Test func trimKeepsFileAndLinesAppendedThroughOpenDescriptor() throws {
    let dir = try tempDir()
    let file = dir.appending(path: "s")
    try write(dir, "s", (0..<3000).map { "\(200 + $0)\tPreToolUse\tBash\t\t\n" }.joined())
    let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
    // The hook helper opens with O_APPEND; a line it writes after the trim must reach the file, not an unlinked one.
    let fd = open(file.path, O_WRONLY | O_APPEND)
    defer { close(fd) }
    pruneStateFiles(dir: dir, liveIds: nil, maxBytes: 1024)
    let line = Array("9999\tStop\t\t0\t\n".utf8)
    #expect(Darwin.write(fd, line, line.count) == line.count)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int == inode)
    let kept = try String(contentsOf: file, encoding: .utf8)
    #expect(kept.split(separator: "\n").count == 65)
    #expect(HookState.parse(kept)?.last.event == "Stop")
}

@Test func trimKeepsAnOpenWait() throws {
    let dir = try tempDir()
    func line(_ s: Double, _ event: String, _ detail: String) -> String {
        HookLine(at: Date(timeIntervalSince1970: s), event: event, detail: detail, backgroundTasks: nil, cronSchedules: []).encoded
    }
    let file = dir.appending(path: "s1")
    let text = line(1, "PermissionRequest", "Bash") + (2...200).map { line(Double($0), "PostToolUse", "Read") }.joined()
    try text.write(to: file, atomically: true, encoding: .utf8)
    pruneStateFiles(dir: dir, liveIds: nil, maxBytes: 100)
    let kept = try String(contentsOf: file, encoding: .utf8)
    #expect(kept.split(separator: "\n").count == 65)
    #expect(HookState.parse(kept)?.last.event == "PermissionRequest")
}
