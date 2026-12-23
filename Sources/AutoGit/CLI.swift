import AutoGitCore
import Foundation

/// `Rounds --house-rules-dry-run`: one pass with no writes, printed to stdout, then exit. Rules that are off run too,
/// marked "[rule off]", and a review with no bot picked has the mark "[no bot picked]". For checks from a terminal; the app's Dry Run shows the same actions.
/// shortcut: it also shows a PR that the reviewer was asked for already, give `asked` when the CLI reads the record.
/// It writes nothing to the record: the app is its only writer (ADR 0002).
enum CLI {
    static func runIfAsked() {
        guard CommandLine.arguments.contains("--house-rules-dry-run") else { return }
        // Off means that no `gh` runs, from the terminal too.
        guard AutoGitFeature.isEnabled else {
            print("error House Rules is off. Turn it on in Rounds, on the Schedule page.")
            exit(1)
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let (config, configError) = loadConfig()
            if let configError { print("error \(configError)"); exit(1) }
            let started = Date()
            let f = await GitHub.fetch(config: config, withApprove: Pass.approveRuns(config.approve, includeOff: true))
            guard let snap = f.snapshot else { print("error \(f.error ?? f.state?.statusWarning ?? "unknown")"); exit(1) }
            let stamp = Pass.stamp(started)
            for action in Pass.plan(snap, config: config, includeOff: true) {
                print("\(stamp) \(line(action, config))")
            }
            FileHandle.standardError.write(Data(String(format: "fetch %.2f s\n", Date().timeIntervalSince(started)).utf8))
            done.signal()
        }
        done.wait()
        exit(0)
    }

    static func line(_ action: Pass.Action, _ config: ConfigFields) -> String {
        var isMerge = false, noBot = false
        switch action {
        case .merge, .close: isMerge = true
        case .review: noBot = config.approve.needsBot
        case .approve: break
        case .skip(_, let who, _, _): isMerge = who == "merge"
        }
        let off = isMerge ? !config.merge.enabled : !config.approve.enabled
        return action.line(done: false) + (off ? " [rule off]" : "") + (noBot ? " [no bot picked]" : "")
    }
}
