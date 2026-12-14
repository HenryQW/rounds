import Foundation

public enum Shell {
    /// A call that takes longer is stopped: a network that drops packets can hold gh for a long time, and a pass that
    /// never ends stops every later pass (JOB-2).
    public static let timeout: Duration = .seconds(120)

    public struct Timeout: LocalizedError {
        let program: String
        let seconds: Int64
        public var errorDescription: String? { "\(program) did not answer in \(seconds) s and was stopped." }
    }

    /// Runs a program off the main thread and collects its output. A program that runs longer than `timeout` is stopped,
    /// and the call throws `Timeout`. `input` is the child's stdin, from a temp file: a child that exits without reading
    /// a file cannot raise SIGPIPE in the app, as with a pipe.
    /// No `waitUntilExit`: on a pool thread with no run loop it can miss the exit and never return (seen 2026-12-07).
    public static func run(_ path: String, _ args: [String], env: [String: String]? = nil, input: Data? = nil,
                           timeout: Duration = Shell.timeout) async throws -> CommandResult {
        let p = Process()
        p.executableURL = URL(filePath: path)
        p.arguments = args
        if let env { p.environment = env }
        if let input {
            let file = FileManager.default.temporaryDirectory.appending(path: "auto-git-input-\(UUID().uuidString)")
            try input.write(to: file)
            // The open handle keeps the data after the name is removed, so no file stays behind.
            defer { try? FileManager.default.removeItem(at: file) }
            p.standardInput = try FileHandle(forReadingFrom: file)
        }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        // The stream keeps the status when the child exits before the await below.
        let (exit, exited) = AsyncStream.makeStream(of: Int32.self)
        p.terminationHandler = { exited.yield($0.terminationStatus); exited.finish() }
        try p.run()
        let stopped = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return false }
            p.terminate()
            return true
        }
        // Read both pipes at the same time: a full pipe would block the child otherwise.
        let outHandle = out.fileHandleForReading, errHandle = err.fileHandleForReading
        let outTask = Task.detached { outHandle.readDataToEndOfFile() }
        let errTask = Task.detached { errHandle.readDataToEndOfFile() }
        let o = await outTask.value, e = await errTask.value
        var status: Int32 = -1
        for await s in exit { status = s }
        stopped.cancel()
        if await stopped.value { throw Timeout(program: URL(filePath: path).lastPathComponent, seconds: timeout.components.seconds) }
        return CommandResult(status: status, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
    }
}
