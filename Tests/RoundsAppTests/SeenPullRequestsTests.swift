import AutoGitCore
import Testing
@testable import Rounds

@Test func anOpenedPullRequestRingsAgainOnlyForANewReason() {
    func pr(_ number: Int, _ reasons: String...) -> PRRow {
        PRRow(id: "https://github.com/acme/api/pull/\(number)", mark: .ciFailing, title: "PR \(number)", subtitle: "acme/api #\(number)",
              reasons: reasons.map { Chip($0, tone: .failed) })
    }
    var seen = SeenPullRequests()
    seen.mark([pr(1, "CI failing", "Changes requested")])
    #expect(seen.contains(pr(1, "CI failing", "Changes requested")))
    // A reason that went away is no news; a new one is.
    #expect(seen.contains(pr(1, "Changes requested")))
    #expect(!seen.contains(pr(1, "Changes requested", "Merge conflicts")))
    #expect(!seen.contains(pr(2, "CI failing")))
    // The marks go through the user defaults unchanged.
    #expect(SeenPullRequests(seen.stored) == seen)
    // A pull request that left the list loses its mark, so it rings when it comes back.
    seen.keep([pr(2, "CI failing")])
    #expect(!seen.contains(pr(1, "Changes requested")) && seen.reasons.isEmpty)
}
