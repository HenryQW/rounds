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
    public var message: String { parts.joined(separator: "\n\n") }

    /// The first part only: the stdout of a failed query is the reply of GitHub, for example an HTML page.
    /// Each line one time: GitHub gives one error for each part of a query, and gh puts "gh: " before the first only.
    var reason: String {
        var seen: Set<String> = []
        return (parts.first ?? "").split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty && seen.insert($0.hasPrefix("gh: ") ? String($0.dropFirst(4)) : $0).inserted }
            .joined(separator: " ")
    }

    /// No token leaves here: the text goes to the log, the record and the screen.
    private var parts: [String] {
        [err, out].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
                of: #"\bgh[opsur]_[\w.-]+|github_pat_\w+|(?i:authorization"?:\s*\S+\s+\S+|(?<=access_token=)[^&\s"]+)|(?<=://)[^/\s@]+(?=@)"#, with: "***", options: .regularExpression)
        }.filter { !$0.isEmpty }
    }

    /// GitHub (a 5xx, or its 10 s limit for a query) or the network failed, so the same read can work a moment later.
    /// gh has no exit status for it, only its text.
    public var isShortFailure: Bool {
        status != 0 && err.range(of: #"HTTP 50[0234]|(Get|Post) "https://|(dial|read|write) tcp|error connecting to|unexpected EOF|unexpected end of JSON input|stream error|respond to your request in time|Something went wrong while executing your query"#,
                                 options: .regularExpression) != nil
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

    /// The words of a gh problem (GH-2). Every place that names one uses them: the Tickets page, the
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

    /// The problem state after a query, or nil when the query worked. `gh auth status` runs only after a failed query, so a
    /// refresh that works costs no extra gh call. nil `ghPath` means gh was not found.
    public static func problem(ghPath: String?, query: CommandResult?, authStatus: CommandResult?) -> GitHubState? {
        guard ghPath != nil else { return .notInstalled }
        guard let query else { return .failed("The GitHub query did not run.") }
        if query.status == 0 { return nil }
        if let authStatus, authStatus.status != 0 { return .notSignedIn }
        let text = "\(exited) \(query.status). \(query.reason)"
        return .failed(text.count > 300 ? text.prefix(299) + "…" : text)
    }

    private static let exited = "gh exited with status"

    /// Each failed gh call is the same error for the user: the text can hold a request ID or a port that is new each time.
    public static func isSameError(_ a: String?, _ b: String?) -> Bool {
        a == b || [a, b].allSatisfy { $0?.hasPrefix(exited) == true }
    }
}
