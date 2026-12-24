import Foundation
import Testing
@testable import Rounds

@Test
func gitHubIsCheckedAgainAfterAFailureAndWaitsLongerEachTime() {
    var github = Channel(), now = Date()
    // A lookup failed: offline, and the check waits.
    github.failed()
    #expect(!github.needsCheck(.offline, now: now))
    var waits: [TimeInterval] = []
    for _ in 0..<6 {
        now = github.retryAt
        #expect(github.needsCheck(.offline, now: now))
        github.checked(.offline, now: now)
        waits.append(github.retryAt.timeIntervalSinceNow.rounded())
    }
    #expect(waits == [60, 120, 240, 480, 600, 600])
    // A check that ends during a wait does not make it longer.
    let wait = github.retryAt
    github.checked(.offline, now: Date())
    #expect(github.retryAt == wait)
    // Signed in: the lookups go out now, and one that fails again waits as long as before.
    github.checked(.signedIn("user"), now: now)
    #expect(github.ready(Date()))
    #expect(!github.needsCheck(.signedIn("user"), now: Date()))
    github.failed()
    #expect(github.retryAt.timeIntervalSinceNow > 590)
    github.succeeded()
    github.failed()
    #expect(github.retryAt.timeIntervalSinceNow < 31)
}
