import Foundation

/// A finished command: exit status and output.
public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let out: String
    public let err: String

    public init(status: Int32, out: String, err: String) {
        self.status = status
        self.out = out
        self.err = err
    }

    /// stderr then stdout, for an alert.
    public var message: String {
        [err, out].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

public struct GitHubUser: Equatable, Sendable {
    public let login: String
    public let avatarURL: URL?

    public init(login: String, avatarURL: URL?) {
        self.login = login
        self.avatarURL = avatarURL
    }
}

/// What the GitHub CLI can do for the app now.
public enum GitHubState: Equatable, Sendable {
    case signedIn(GitHubUser)
    case notInstalled
    case notSignedIn
    case failed(String)

    /// Start and Run Now are off: the job cannot work without a signed-in gh.
    public var blocksJob: Bool { self == .notInstalled || self == .notSignedIn }

    public static let installCommand = "brew install gh"
    public static let loginCommand = "gh auth login"

    /// The words of a gh problem (GH-2). Every place that names one uses them: the Tickets page of Rounds Settings, the
    /// hover card, the status row, My PRs and the alerts.
    public static let notFoundText = "gh not found"
    public static let notSignedInText = "gh not signed in"
    public static let errorText = "gh error"

    /// The gh binary: the Homebrew folders, then `~/.local/bin`, then each PATH directory. Rounds and House Rules both
    /// search here, so they never disagree on "gh not found" (GH-2). An app started from Finder has no shell PATH.
    public static func findGH(path: String, home: String, isExecutable: (String) -> Bool) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"] + path.split(separator: ":").map(String.init)
        return dirs.map { "\($0)/gh" }.first(where: isExecutable)
    }

    /// The problem state after the PR query, or nil when the query worked. `gh auth status` runs only after a failed
    /// query, so a working refresh costs one gh call. nil `ghPath` means gh was not found.
    public static func problem(ghPath: String?, query: CommandResult?, authStatus: CommandResult?) -> GitHubState? {
        guard ghPath != nil else { return .notInstalled }
        guard let query else { return .failed("The GitHub query did not run.") }
        if query.status == 0 { return nil }
        if let authStatus, authStatus.status != 0 { return .notSignedIn }
        return .failed("gh exited with status \(query.status). \(query.message)")
    }
}
