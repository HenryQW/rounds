import Foundation
import Synchronization

public enum Shell {
    /// A call that takes longer is stopped: a network that drops packets can hold gh for a long time, and a pass that
    /// never ends stops every later pass (JOB-2).
    public static let timeout: Duration = .seconds(120)

    public struct Timeout: LocalizedError {
        let program: String
        let seconds: Int64
        public var errorDescription: String? { "\(program) did not answer in \(seconds) s and was stopped." }
    }

    /// Starts a child process and collects its output. A program that runs longer than `timeout` gets SIGTERM,
    /// SIGKILL 2 s later, and the call throws `Timeout`, unless it still ends with status 0. A cancelled call stops its program in the same way and throws
    /// `CancellationError`. The result counts from the exit: output that a background child
    /// still holds open is not waited for past a short time. `input` is the child's stdin, from a temp file: a child that exits without reading
    /// a file cannot raise SIGPIPE in the app, as with a pipe.
    /// No `waitUntilExit`: on a pool thread with no run loop it can miss the exit and never return (seen 2026-12-07).
    public static func run(_ path: String, _ args: [String], env: [String: String]? = nil, input: Data? = nil,
                           timeout: Duration = Shell.timeout, isolation: isolated (any Actor)? = nil) async throws -> CommandResult {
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
        let out = Output(), err = Output()
        p.standardOutput = out.pipe
        p.standardError = err.pipe
        // The stream keeps the status when the child exits before the await below.
        let (exit, exited) = AsyncStream.makeStream(of: Int32.self)
        p.terminationHandler = { exited.yield($0.terminationStatus); exited.finish() }
        do {
            try p.run()
        } catch {
            out.close()
            err.close()
            throw error
        }
        let pid = p.processIdentifier
        // Ends at the time limit, or at once when the caller is cancelled.
        let limit = Task { try? await Task.sleep(for: timeout) }
        let stopped = Task {
            _ = await limit.value
            if Task.isCancelled { return false }
            p.terminate()
            if (try? await Task.sleep(for: .seconds(2))) != nil { kill(pid, SIGKILL) }
            return true
        }
        // A task of its own: a cancelled caller would leave the stream before the exit.
        let ended = Task { await exit.first { _ in true } ?? -1 }
        let status = await withTaskCancellationHandler { await ended.value } onCancel: { limit.cancel() }
        stopped.cancel()
        limit.cancel()
        let o = await out.data(), e = await err.data()
        if await stopped.value {
            try Task.checkCancellation()
            // A program that ended well as its time came did its work: a merge is not reported as failed.
            if status != 0 { throw Timeout(program: URL(filePath: path).lastPathComponent, seconds: timeout.components.seconds) }
        }
        return CommandResult(status: status, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
    }

    /// One output pipe, read as the bytes come, so a full pipe never blocks the child.
    private final class Output: Sendable {
        let pipe = Pipe()
        private let bytes = Mutex(Data())
        private let (end, ended) = AsyncStream.makeStream(of: Never.self)

        init() {
            pipe.fileHandleForReading.readabilityHandler = { [self] h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    self.ended.finish()
                } else {
                    self.bytes.withLock { $0.append(chunk) }
                }
            }
        }

        /// The bytes after the child exited: at the end of the pipe, or after 1 s while a background child holds it open.
        func data() async -> Data {
            await withTaskGroup(of: Void.self) { g in
                g.addTask { [end] in for await _ in end {} }
                g.addTask { try? await Task.sleep(for: .seconds(1)) }
                await g.next()
                g.cancelAll()
            }
            close()
            return bytes.withLock { $0 }
        }

        /// Ends the reads. The handler holds this object, so the pipe closes only after it is gone.
        func close() { pipe.fileHandleForReading.readabilityHandler = nil }
    }
}
