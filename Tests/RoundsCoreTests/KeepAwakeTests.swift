import Foundation
import Testing
@testable import RoundsCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

@Test func keepAwakeEndsWithItsTime() {
    var s = AwakeSession()
    s.start(until: at(15))
    s.update(now: at(14.5), running: [])
    #expect(s.hold == .until(at(15)))
    #expect(s.minutesLeft(now: at(14.5)) == 1)
    s.update(now: at(15), running: [])
    #expect(s.hold == nil)
    #expect(s.minutesLeft(now: at(15)) == nil)
}

@Test func keepAwakeEndsWithTheLastSelectedApp() {
    var s = AwakeSession()
    s.update(now: t0, running: ["a", "b"])
    #expect(s.hold == .apps(["a", "b"]))
    s.update(now: t0, running: ["b"])
    #expect(s.hold == .apps(["b"]))
    s.update(now: t0, running: [])
    #expect(s.hold == nil)
}

@Test func keepAwakeEndsWhenTheTimeEndsAndTheAppQuitsAtOnce() {
    var s = AwakeSession()
    s.update(now: t0, running: ["a"])
    s.start(until: at(15))
    s.update(now: at(15), running: [])
    #expect(s.hold == nil)
}

@Test func keepAwakeStaysOnForASelectedAppAfterTheTimeEnds() {
    var s = AwakeSession()
    s.update(now: t0, running: ["a"])
    s.start(until: at(15))
    #expect(s.hold == .until(at(15)))
    s.update(now: at(15), running: ["a"])
    #expect(s.hold == .apps(["a"]))
}

@Test func keepAwakeStaysStoppedUntilASelectedAppStartsAgain() {
    var s = AwakeSession()
    s.update(now: t0, running: ["a"])
    s.stop()
    #expect(s.hold == nil)
    s.update(now: at(1), running: ["a"])
    #expect(s.hold == nil)
    s.update(now: at(2), running: ["a", "b"])
    #expect(s.hold == nil)
    s.update(now: at(3), running: [])
    s.update(now: at(4), running: ["b"])
    #expect(s.hold == .apps(["b"]))
}

@Test func aStartAfterStopKeepsAwakeAgain() {
    var s = AwakeSession()
    s.update(now: t0, running: ["a"])
    s.stop()
    s.start(until: at(15))
    #expect(s.hold == .until(at(15)))
    // The start also ends the stop for the app.
    s.update(now: at(15), running: ["a"])
    #expect(s.hold == .apps(["a"]))
}

@Test func keepAwakeStopWithNoAppLetsTheNextAppStart() {
    var s = AwakeSession()
    s.start(until: nil)
    #expect(s.hold == .indefinite)
    s.stop()
    #expect(s.hold == nil)
    s.update(now: t0, running: ["a"])
    #expect(s.hold == .apps(["a"]))
}
