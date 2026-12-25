import Foundation
import Testing
@testable import RoundsCore

private func entry(_ type: String, _ message: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: ["type": type, "message": message])
    return String(decoding: data, as: UTF8.self)
}
private func user(_ text: String) -> String { entry("user", ["role": "user", "content": text]) }
private func assistantText(_ text: String, stop: String = "end_turn") -> String {
    entry("assistant", ["role": "assistant", "stop_reason": stop, "content": [["type": "text", "text": text]]])
}
private func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> String {
    entry("assistant", ["role": "assistant", "stop_reason": "tool_use", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]])
}
private func toolResult(_ id: String) -> String {
    entry("user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]])
}
private let noise = #"{"type":"attachment","attachment":{}}"# + "\n" + #"{"type":"cost-state"}"#
private func tail(_ lines: [String]) -> LastMessage { LastMessage.parse(Data((lines.joined(separator: "\n") + "\n").utf8)) }

@Test func endTurnIsDetected() {
    let t = tail([user("hi"), assistantText("All done."), noise])
    #expect(t == .endTurn)
}

@Test func interruptMarkerIsDetected() {
    #expect(tail([toolUse("t1", "Bash", ["command": "sleep 30"]), toolResult("t1"), user("[Request interrupted by user for tool use]")]) == .interrupted)
    let listForm = entry("user", ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]])
    #expect(tail([assistantText("x"), listForm]) == .interrupted)
}

@Test func otherLastMessageIsInProgress() {
    #expect(tail([user("do it")]) == .inProgress)
    #expect(tail([assistantText("thinking", stop: "tool_use")]) == .inProgress)
}

@Test func noMessagesIsUnknown() {
    #expect(tail([noise]) == .unknown)
}

@Test func oversizedLastLineReadsLargerTail() throws {
    let file = try tempDir().appending(path: "t.jsonl")
    let big = assistantText(String(repeating: "x", count: 100_000))
    try Data((user("hi") + "\n" + big + "\n").utf8).write(to: file)
    #expect(LastMessage.parse(readTail(file)) == .endTurn)
    // Longer than the larger tail too: no complete line, so unknown.
    try Data((user("hi") + "\n" + assistantText(String(repeating: "x", count: 1_100_000)) + "\n").utf8).write(to: file)
    #expect(LastMessage.parse(readTail(file)) == .unknown)
}

@Test func smallFileReadsWhole() throws {
    let file = try tempDir().appending(path: "t.jsonl")
    try Data((assistantText("only") + "\n").utf8).write(to: file)
    #expect(LastMessage.parse(readTail(file)) == .endTurn)
}

@Test func findsTranscriptBySimpleEncoding() throws {
    let root = try tempDir()
    let dir = root.appending(path: "-Users-test-proj--claude-wt")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data().write(to: dir.appending(path: "abc.jsonl"))
    #expect(transcriptURL(cwd: "/Users/test/proj/.claude/wt", cliSessionId: "abc", projectsRoot: root)?.deletingLastPathComponent().lastPathComponent == dir.lastPathComponent)
}

@Test func findsTranscriptWhenFolderNameDiffers() throws {
    let root = try tempDir()
    let dir = root.appending(path: "something-else")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data().write(to: dir.appending(path: "abc.jsonl"))
    #expect(transcriptURL(cwd: "/Users/test/my proj_x", cliSessionId: "abc", projectsRoot: root)?.lastPathComponent == "abc.jsonl")
    #expect(transcriptURL(cwd: "/Users/test/my proj_x", cliSessionId: "abc", projectsRoot: root, allowFallback: false) == nil)
    let direct = root.appending(path: "-Users-test-my-proj-x")
    try FileManager.default.createDirectory(at: direct, withIntermediateDirectories: true)
    try Data().write(to: direct.appending(path: "abc.jsonl"))
    #expect(transcriptURL(cwd: "/Users/test/my proj_x", cliSessionId: "abc", projectsRoot: root, allowFallback: false) == direct.appending(path: "abc.jsonl"))
    #expect(transcriptURL(cwd: "/Users/test/none", cliSessionId: "zzz", projectsRoot: root) == nil)
}


@Test func wrapUpQuestionIsDetected() {
    let wrap = "mcp__ccd_turn__wrap_up"
    #expect(tail([user("go"), toolUse("w1", wrap, ["recap": "r", "ask": "Commit now?"]), toolResult("w1"), assistantText("Done.")]) == .question)
    // No question, or a newer prompt after it: the turn just ended.
    #expect(tail([user("go"), toolUse("w1", wrap, ["recap": "r"]), toolResult("w1"), assistantText("Done.")]) == .endTurn)
    #expect(tail([toolUse("w1", wrap, ["recap": "r", "ask": "Commit now?"]), toolResult("w1"), assistantText("Done."),
                  user("yes"), assistantText("Committed.")]) == .endTurn)
}

/// A session with no hook state yet shows a wait from the tool call that has no result.
@Test func toolCallThatWaitsForTheUserIsDetected() {
    #expect(tail([user("go"), toolUse("q1", "AskUserQuestion", ["questions": []])]) == .waiting("Question"))
    #expect(tail([toolUse("p1", "ExitPlanMode", [:])]) == .waiting("Plan approval"))
    #expect(tail([toolUse("s1", "mcp__ccd_session__start_session", ["initiation": "offer"])]) == .waiting("New session"))
    // Answered, or a call that does not wait: the turn goes on.
    #expect(tail([toolUse("q1", "AskUserQuestion", [:]), toolResult("q1")]) == .inProgress)
    #expect(tail([toolUse("s1", "mcp__ccd_session__start_session", ["initiation": "user_asked"])]) == .inProgress)
}

/// The tools that run with a question can write more than 64 KB after it.
@Test func aQuestionBehindLargeResultsIsNotAnswered() throws {
    let file = try tempDir().appending(path: "t.jsonl")
    func tail(_ size: Int, _ end: [String]) throws -> LastMessage {
        let big = entry("user", ["role": "user", "content": [["type": "tool_result", "tool_use_id": "r1", "content": String(repeating: "x", count: size)]]])
        let lines = [toolUse("q1", "AskUserQuestion", [:]), toolUse("r1", "Read", [:]), big, toolUse("r2", "Read", [:]), toolResult("r2")] + end
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return LastMessage.parse(readQuestionTail(file), openQuestion: true)
    }
    #expect(try tail(100, []) == .waiting("Question"))
    #expect(try tail(100_000, []) == .waiting("Question"))
    #expect(try tail(100_000, [toolResult("q1")]) == .inProgress)
    // Too far back to find: no proof of an answer. The end of the turn is proof.
    #expect(try tail(1_100_000, []) == .unknown)
    #expect(try tail(1_100_000, [assistantText("Done.")]) == .endTurn)
    #expect(try tail(1_100_000, [user("[Request interrupted by user]")]) == .interrupted)
}

@Test func firstUserPromptSkipsMetaWrappersAndToolResults() {
    func line(_ extra: [String: Any], _ content: Any) -> String {
        let o: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]].merging(extra) { $1 }
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }
    let text = "[x](https://linear.app/a/issue/BBQ-1)"
    let lines = [
        line(["isMeta": true], "meta text"),
        line([:], "<command-name>/clear</command-name>"),
        toolResult("t1"),
        line([:], [["type": "text", "text": "<system-reminder>be brief</system-reminder>"], ["type": "text", "text": text]]),
        user("later prompt"),
    ]
    #expect(firstUserPrompt(claudeTranscript: Data(lines.joined(separator: "\n").utf8)) == text)
    #expect(firstUserPrompt(claudeTranscript: Data([lines[0], lines[1], lines[2], assistantText("hi")].joined(separator: "\n").utf8)) == nil)
    #expect(firstUserPrompt(claudeTranscript: Data((user("fix BBQ-2") + "\n" + #"{"type":"user","mess"#).utf8)) == "fix BBQ-2")
    #expect(firstUserPrompt(claudeTranscript: Data((#"{"type":"user","mess"#).utf8)) == nil)
}

/// A sidechain (a subagent's prompt) is not the user's, and an injected block after leading whitespace is still one.
@Test func firstUserPromptSkipsSidechainsAndIndentedWrappers() {
    let sidechain = String(decoding: try! JSONSerialization.data(withJSONObject: [
        "type": "user", "isSidechain": true, "message": ["role": "user", "content": "subagent task BBQ-9"],
    ]), as: UTF8.self)
    let lines = [sidechain, user("\n  <system-reminder>BBQ-8</system-reminder>"), user("fix BBQ-1")]
    #expect(firstUserPrompt(claudeTranscript: Data(lines.joined(separator: "\n").utf8)) == "fix BBQ-1")
}

@Test func countsOnlyRecentSubagentTranscripts() throws {
    let root = try tempDir()
    let transcript = root.appending(path: "abc.jsonl")
    #expect(liveSubagents(transcript: transcript) == 0)
    let dir = root.appending(path: "abc/subagents")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let now = Date()
    for (name, age) in [("agent-a.jsonl", 10.0), ("agent-b.jsonl", 300), ("agent-a.meta.json", 10)] {
        let f = dir.appending(path: name)
        try Data().write(to: f)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: f.path)
    }
    #expect(liveSubagents(transcript: transcript, now: now) == 1)
}
