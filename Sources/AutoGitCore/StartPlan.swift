import Foundation

/// What Start does with the current settings, in plain words, for the confirmation of Start (JOB-1, D53). A function
/// that does nothing says so: Start must not look as if it approves or merges when it does not.
public enum StartPlan {
    public static func text(_ c: ConfigFields) -> String {
        let approve = !c.approve.enabled ? "Auto Review is off, so it approves nothing."
            // With no author, and none on request, the approve function does not run (`Pass.approveRuns`).
            : c.approve.authors.isEmpty && !c.approve.readsRequests ? "Auto Review has no authors, so it approves nothing."
            : c.approve.needsBot ? "Auto Review has no bot, so it approves nothing and asks nobody."
            : !c.approve.reviewer.isEmpty ? "Asks \(c.approve.reviewer) to review \(reviewed(c.approve))."
            : "Approves open PRs from \(list(c.approve.authors))."
        let paused = c.merge.isStagingPaused
        let bases = paused ? c.merge.bases.filter { $0 != MergeSettings.stagingBase } : c.merge.bases
        let merge = !c.merge.enabled ? "Auto Merge is off, so it merges nothing."
            // A PR merges only into a base of the list (`MergeRules.blocks`).
            : c.merge.bases.isEmpty ? "Auto Merge has no base branch, so it merges nothing."
            : bases.isEmpty ? "Auto Merge merges nothing."
            : "Merges your PRs into \(list(bases))."
        let pause = c.merge.enabled && paused ? " Staging automatic merges are paused." : ""
        return "\(approve) \(merge)\(pause) A pass runs now, then every \(c.intervalMinutes) min."
    }

    private static func reviewed(_ s: ApproveSettings) -> String {
        ((s.authors.isEmpty ? [] : ["open PRs from \(list(s.authors))"])
            + (s.readsRequests ? ["PRs from \(list(s.requestAuthors)) when someone asks you for a review"] : [])).joined(separator: ", and ")
    }

    /// "a", "a and b", "a, b and c": the same text in every locale, as the rest of the sentence is.
    static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : "\(items.dropLast().joined(separator: ", ")) and \(items[items.count - 1])"
    }
}
