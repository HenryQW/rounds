import AppKit
import AutoGitCore
import Foundation
import Synchronization

/// The alerts that wait or are open, by title and message.
@MainActor private var openAlerts: Set<[String]> = []

/// A plain alert, without a wait for its answer. Without the Rounds window the app has no Dock icon, so it comes to the
/// front first. The run loop starts it: a modal session inside a job of the main queue holds all later jobs, and with
/// them every session state, pass and message to the phone, until the user clicks OK. A second alert waits for the first;
/// the same alert again does not show, because each pass and each refresh can report the same fault with nobody at the Mac.
@MainActor func showAlert(_ title: String, _ message: String,
                          run: @escaping @MainActor (NSAlert) -> Void = { NSApp.activate(ignoringOtherApps: true); $0.runModal() }) {
    guard openAlerts.insert([title, message]).inserted else { return }
    RunLoop.main.perform {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            run(alert)
            openAlerts.remove([title, message])
        }
    }
}

/// The answer to `confirm`: the button that names the action, the second button, or Cancel.
enum Confirmation { case action, second, cancel }

/// A confirmation with a text button that names the action; Cancel is the Escape key. `second` adds one more button
/// between the two, for a safe way to the same goal.
@MainActor func confirm(_ title: String, _ text: String, button: String, second: String? = nil) -> Confirmation {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: button)
    if let second { alert.addButton(withTitle: second) }
    alert.addButton(withTitle: "Cancel")
    switch alert.runModal() {
    case .alertFirstButtonReturn: return .action
    case .alertSecondButtonReturn where second != nil: return .second
    default: return .cancel
    }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let oldConfigFileToImport = home.appending(path: ".config/auto-git/config.json")
    static let log = home.appending(path: "Library/Logs/auto-git.log")
    /// Demo mode uses a placeholder record in the temp folder, never the user's.
    static let store = Demo.isOn ? Demo.store : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Auto Git/auto-git.sqlite")
}

/// Calls the GitHub CLI. A launched app gets a short PATH, so Homebrew's folders come first.
enum GitHub {
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        return env
    }

    /// The gh binary: Homebrew paths, `~/.local/bin`, then PATH; nil when gh is not installed.
    static func ghPath() -> String? {
        GitHubState.findGH(path: environment["PATH"] ?? "", home: Paths.home.path,
                           isExecutable: FileManager.default.isExecutableFile(atPath:))
    }

    /// A gh call that failed, with the state that the page shows (GH-2).
    struct Problem: LocalizedError {
        let state: GitHubState
        var errorDescription: String? { state.reason }
    }

    /// Runs one gh read and returns its output, or throws the `Problem`. Only a read is retried here, never a write. A
    /// short failure skips `gh auth status`: with no network that command fails too, and would say "not signed in".
    static func read(_ gh: String, _ args: [String], waits: [Duration] = [.seconds(2), .seconds(5)]) async throws -> Data {
        let env = environment
        var r = try await Shell.run(gh, args, env: env)
        for wait in waits where r.isShortFailure {
            try await Task.sleep(for: wait)
            r = try await Shell.run(gh, args, env: env)
        }
        let auth = r.status == 0 || r.isShortFailure ? nil : try await Shell.run(gh, ["auth", "status"], env: env)
        if let problem = GitHubState.problem(ghPath: gh, query: r, authStatus: auth) { throw Problem(state: problem) }
        return Data(r.out.utf8)
    }

    struct Fetch {
        var state: GitHubState?
        var snapshot: GitHubData.Snapshot?
        var error: String?
        var gh: String?

        /// Why there is no snapshot.
        var failure: String { error ?? state?.reason ?? "unknown error" }
    }

    /// One GraphQL call, and one more for new or edited PR bodies that `bodies` lacks (GH-4). `gh auth status` runs
    /// only when a call fails, to tell "not signed in" from other errors.
    static func fetch(config c: ConfigFields, withApprove: Bool, bodies: GitHubData.Bodies = [:]) async -> Fetch {
        // Demo mode runs no gh.
        if Demo.isOn { return Fetch(state: Demo.state == .signIn ? .notSignedIn : .signedIn(Demo.user), snapshot: Demo.snapshot(now: Date())) }
        var f = Fetch()
        f.gh = ghPath()
        guard let gh = f.gh else { f.state = .notInstalled; return f }
        func graphql(_ query: String, _ fields: [String]) async throws -> Data {
            try await read(gh, ["api", "graphql", "-f", "query=\(query)"] + fields.flatMap { ["-f", $0] })
        }
        do {
            let search = withApprove ? GitHubData.searchFields(c.approve) : []
            let json = try await graphql(GitHubData.query(withApprove ? c.approve : nil, withBodies: bodies.isEmpty), search)
            var snap = try GitHubData.parse(json, teamKeys: c.linearTeamKeys, bodies: bodies)
            if !snap.missingBodies.isEmpty {
                let more = try await graphql(GitHubData.bodyQuery, snap.missingBodies.map { "ids[]=\($0)" })
                let all = try bodies.merging(GitHubData.parseBodies(more)) { $1 }
                snap = try GitHubData.parse(json, teamKeys: c.linearTeamKeys, bodies: all)
            }
            // Skip paths: the files of the PRs that every other rule would approve, so a pass asks for few (D40).
            if withApprove, !c.approve.skipPaths.isEmpty {
                let ids = snap.approveCandidates
                    .filter { !$0.id.isEmpty && ApproveRules.block($0, settings: c.approve) == nil }.map(\.id)
                for chunk in stride(from: 0, to: ids.count, by: 100).map({ Array(ids[$0..<min($0 + 100, ids.count)]) }) {
                    snap.addFiles(try GitHubData.parseFiles(try await graphql(GitHubData.filesQuery, chunk.map { "ids[]=\($0)" })))
                }
            }
            f.snapshot = snap
            f.state = .signedIn(snap.user)
        } catch let p as Problem {
            f.state = p.state
        } catch {
            f.error = error.localizedDescription
        }
        return f
    }

    struct MergedFetch {
        /// The gh problem that stopped the fetch; nil when gh worked.
        var state: GitHubState?
        /// Every merge in the windows; nil when the fetch failed.
        var prs: [MergedPR]?
        var error: String?
    }

    /// The user's merges in each window (MGD-3): one search call a page of 100, in halves for a window with more than
    /// 1000 hits. `gh auth status` runs only when a call fails.
    static func fetchMerged(_ windows: [DateInterval]) async -> MergedFetch {
        // Demo mode runs no gh: its record holds the merges.
        if Demo.isOn { return MergedFetch(prs: []) }
        guard let gh = ghPath() else { return MergedFetch(state: .notInstalled) }
        do {
            var all: [MergedPR] = []
            for window in windows {
                all += try await MergedSearch.fetch(window) { search, after in
                    try await read(gh, ["api", "graphql", "-f", "query=\(MergedSearch.query)", "-f", "q=\(search)"]
                        + (after.map { ["-f", "after=\($0)"] } ?? []))
                }
            }
            return MergedFetch(prs: all)
        } catch let p as Problem {
            return MergedFetch(state: p.state)
        } catch {
            return MergedFetch(error: error.localizedDescription)
        }
    }

    /// The details of one PR (PRS-9): one GraphQL call, only when its row opens (D34). `gh auth status` runs only when
    /// the call fails, as in `fetch`.
    static func details(_ pr: PullRequest) async -> Result<PRDetails, DetailsError> {
        // Demo mode runs no gh.
        if Demo.isOn { return .success(Demo.details(pr)) }
        guard let gh = ghPath() else { return .failure(DetailsError(text: "\(GitHubState.notFoundText).")) }
        do {
            return .success(try PRDetails.parse(try await read(gh, PRDetails.arguments(repo: pr.repo, number: pr.number))))
        } catch {
            return .failure(DetailsError(text: error.localizedDescription))
        }
    }

    struct DetailsError: Error {
        let text: String
    }

    /// Rerun Failed Jobs (PRS-6): one `gh run list`, then one `gh run rerun --failed` for each failed run. Returns the
    /// error text, or nil.
    static func rerunFailedJobs(_ pr: PullRequest) async -> String? {
        if Demo.isOn { return "Demo mode writes nothing to GitHub." }
        guard let gh = ghPath() else { return "\(GitHubState.notFoundText)." }
        do {
            let runs = try Rerun.failedRuns(try await read(gh, Rerun.listArguments(pr)))
            guard !runs.isEmpty else {
                return "\(pr.repo) #\(pr.number) has no failed GitHub Actions run on its last commit. The failed check comes from another service; rerun it there."
            }
            var errors: [String] = []
            for run in runs {
                if let e = await write(gh, Rerun.arguments(pr, run: run)) { errors.append("Run \(run): \(e)") }
            }
            return errors.isEmpty ? nil : errors.joined(separator: "\n")
        } catch {
            return error.localizedDescription
        }
    }

    /// Update Branch (PRS-7): merges the base into the PR's branch with `gh pr update-branch`. Returns the error text,
    /// or nil.
    static func updateBranch(_ pr: PullRequest) async -> String? {
        if Demo.isOn { return "Demo mode writes nothing to GitHub." }
        guard let gh = ghPath() else { return "\(GitHubState.notFoundText)." }
        return await write(gh, MergeRules.updateBranchArguments(pr))
    }

    /// Runs one write (`gh pr review`, `gh pr merge`, `gh run rerun` or `gh pr update-branch`). Returns the error text, or nil.
    @MainActor static func write(_ gh: String, _ args: [String]) async -> String? {
        if Demo.isOn { return "Demo mode writes nothing to GitHub." }
        // Every write to GitHub comes here. The user can turn House Rules off while a pass or a row action runs (GEN-2).
        guard AutoGitFeature.isEnabled else { return AutoGitFeature.turnedOff }
        do {
            let r = try await Shell.run(gh, args, env: environment, isolation: MainActor.shared)
            return r.status == 0 ? nil : "status \(r.status): \(String(r.message.prefix(300)))"
        } catch {
            return error.localizedDescription
        }
    }
}

extension AutoGitFeature {
    private static let connectedWorkspace = Mutex<String?>(nil)

    /// Rounds sets it: the workspace of the Linear key that is connected on its Tickets page, nil with none (SET-9).
    /// Rounds knows House Rules, not the reverse. A pass reads the rules off the main thread, so it has a lock.
    public static var linearWorkspace: String? {
        get { connectedWorkspace.withLock { $0 } }
        set { connectedWorkspace.withLock { $0 = newValue } }
    }
}

/// Reads the rules from the settings; the defaults and an error text when it cannot. Demo mode reads nothing. Each call
/// reads again, so a change made outside the app takes effect at the next tick. The lists and the passes read the
/// rules here, so the workspace of the Linear key that is connected in Rounds is the workspace of their links (SET-9).
func loadConfig() -> (ConfigFields, String?) {
    if Demo.isOn { return (Demo.config, nil) }
    do {
        var fields = try ConfigDocument.load(from: .standard, importing: Paths.oldConfigFileToImport).fields
        fields.linearWorkspace = LinearKeys.workspace(connected: AutoGitFeature.linearWorkspace, saved: fields.linearWorkspace)
        return (fields, nil)
    } catch {
        return (ConfigFields(), error.localizedDescription)
    }
}
