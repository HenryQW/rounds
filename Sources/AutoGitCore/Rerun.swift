import Foundation

/// Rerun Failed Jobs on one of the user's PRs (PRS-6): each failed GitHub Actions run of the head commit, rerun with
/// `--failed` (its failed and cancelled jobs, and the jobs they need).
public enum Rerun {
    static let failed: Set<String> = ["failure", "timed_out", "cancelled"]

    /// `gh run list` for the runs of the PR's head commit.
    public static func listArguments(_ pr: PullRequest) -> [String] {
        ["run", "list", "-R", pr.repo, "--commit", pr.headOid, "--json", "databaseId,conclusion", "-L", "100"]
    }

    /// The ids of the failed runs in `gh run list` output. A run that has not finished has no failed conclusion.
    public static func failedRuns(_ json: Data) throws -> [Int] {
        struct Run: Decodable {
            let databaseId: Int
            let conclusion: String?
        }
        return try JSONDecoder().decode([Run].self, from: json).filter { failed.contains($0.conclusion ?? "") }.map(\.databaseId)
    }

    public static func arguments(_ pr: PullRequest, run: Int) -> [String] {
        ["run", "rerun", String(run), "--failed", "-R", pr.repo]
    }
}
