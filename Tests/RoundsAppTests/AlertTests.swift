import AppKit
import Foundation
import Testing
@testable import AutoGit

/// The alert of a failed write starts in a job of the main queue. The queue must still run its other jobs while the
/// alert is open. `run` stands in for the modal session, so no window shows.
@MainActor @Test func theMainQueueRunsWhileAnAlertIsOpen() async {
    _ = NSApplication.shared
    var shown = "", jobs = 0
    // In a parallel run another test can hold the main queue at that moment, so it gets a few tries.
    for _ in 0..<5 where jobs == 0 {
        await withCheckedContinuation { done in
            showAlert("Cannot Write the Log", "disk full") { alert in
                shown = alert.messageText + ": " + alert.informativeText
                DispatchQueue.main.async { MainActor.assumeIsolated { jobs += 1 } }
                let end = Date().addingTimeInterval(0.5)
                while jobs == 0, Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
                // Before the block ends: a job that runs later does not count.
                if jobs == 0 { jobs = -1 }
                done.resume()
            }
        }
        if jobs < 1 { try? await Task.sleep(for: .milliseconds(200)); jobs = 0 }
    }
    #expect(jobs == 1)
    #expect(shown == "Cannot Write the Log: disk full")
}
