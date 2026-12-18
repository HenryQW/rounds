import Foundation

/// Orca, the agent app whose `orca` program can be the event command (EVT-7). House Rules asks it whether it runs
/// before each sweep, so a notice waits for Orca and uses no try.
public enum Orca {
    /// Whether Orca can take a notice now.
    public enum State: Equatable, Sendable { case running, notRunning, notInstalled }

    public static let program = "/Applications/Orca.app/Contents/Resources/bin/orca"
    public static let timeout: Duration = .seconds(10)

    /// True when the event program is Orca's `orca`: only then does a sweep wait for Orca.
    public static func isOrca(_ command: [String]) -> Bool {
        command.first.map { URL(filePath: $0).lastPathComponent == "orca" } ?? false
    }

    /// `orca status --json` says that the app runs and that its runtime answers. Any other reply is not running.
    public static func isRunning(status json: Data) -> Bool {
        struct Reply: Decodable {
            struct Result: Decodable {
                struct App: Decodable { let running: Bool? }
                struct Runtime: Decodable { let reachable: Bool? }
                let app: App?
                let runtime: Runtime?
            }
            let result: Result?
        }
        guard let r = (try? JSONDecoder().decode(Reply.self, from: json))?.result else { return false }
        return r.app?.running == true && r.runtime?.reachable == true
    }

    /// Runs `<program> status --json` once, in `Events.environment(env)`. A program that is missing is not installed; a
    /// call that fails is not running.
    public static func state(program: String, env: [String: String]?) async -> State {
        guard FileManager.default.isExecutableFile(atPath: program) else { return .notInstalled }
        guard let r = try? await Shell.run(program, ["status", "--json"], env: Events.environment(env), timeout: timeout),
              r.status == 0 else {
            return .notRunning
        }
        return isRunning(status: Data(r.out.utf8)) ? .running : .notRunning
    }
}
