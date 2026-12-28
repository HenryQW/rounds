import Foundation
import IOKit.pwr_mgt
import RoundsCore
import Testing
@testable import Rounds

/// A Mac whose idle time goes to 0 at each move, as the real one does.
@MainActor private final class FakeMac {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var running: Set<String> = []
    var buttonDown = false, canPost = true
    /// macOS drops the event: the idle time goes on.
    var drops = false
    /// Minutes from the start.
    private(set) var moves: [Double] = []
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var lastInput = Date(timeIntervalSince1970: 1_800_000_000)

    func input() { lastInput = now }

    var mac: KeepAwake.Mac {
        .init(now: { self.now }, running: { self.running }, idle: { self.now.timeIntervalSince(self.lastInput) },
              buttonDown: { self.buttonDown }, canPost: { self.canPost },
              postMove: {
                  self.moves.append(self.now.timeIntervalSince(self.start) / 60)
                  if !self.drops { self.lastInput = self.now }
              })
    }

    /// Runs each tick that `awake` asks for until `minutes` from the start, and one there, and returns the number it asked for.
    @discardableResult func run(_ awake: KeepAwake, to minutes: Double) -> Int {
        let end = start.addingTimeInterval(minutes * 60)
        var ticks = 0
        while let next = awake.nextTick, now.addingTimeInterval(next) <= end, ticks < 1000 {
            now += next
            awake.tick()
            ticks += 1
        }
        now = end
        awake.tick()
        return ticks
    }
}

@MainActor private func withAwake(_ body: (KeepAwake, FakeMac, UserDefaults) throws -> Void) rethrows {
    let name = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())").path
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let fake = FakeMac()
    let awake = KeepAwake(defaults: defaults, mac: fake.mac)
    defer { awake.apps = []; awake.stop() }
    try body(awake, fake, defaults)
}

/// The names of the display assertions that macOS has for this process.
private func displayAssertions() throws -> [String] {
    var all: Unmanaged<CFDictionary>?
    try #require(IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess)
    let byProcess = try #require(all?.takeRetainedValue() as? [Int: [[String: Any]]])
    return (byProcess[Int(getpid())] ?? []).filter { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep }
        .compactMap { $0[kIOPMAssertionNameKey] as? String }.filter { $0.hasPrefix("Rounds test: ") }
}

@MainActor @Test func aHoldStaysWhenAnotherFeatureReleasesItsOwn() throws {
    let first = AwakeHold("Rounds test: first"), second = AwakeHold("Rounds test: second")
    (first.isOn, second.isOn) = (true, true)
    #expect(try displayAssertions().sorted() == ["Rounds test: first", "Rounds test: second"])
    first.isOn = false
    #expect(try displayAssertions() == ["Rounds test: second"])
    second.isOn = false
    #expect(try displayAssertions() == [])
}

@MainActor @Test func keepAwakeHoldsTheMacOnlyDuringASession() {
    withAwake { awake, fake, _ in
        #expect(!awake.hold.isOn)
        awake.start(minutes: nil)
        #expect(awake.hold.isOn)
        awake.stop()
        #expect(!awake.hold.isOn)
        #expect(awake.nextTick == nil)
        awake.start(minutes: 2)
        #expect(awake.hold.isOn)
        fake.run(awake, to: 2)
        #expect(!awake.hold.isOn)
        fake.running = ["app"]
        awake.apps = ["app"]
        #expect(awake.hold.isOn)
        fake.running = []
        awake.tick()
        #expect(!awake.hold.isOn)
    }
}

@MainActor @Test func keepAwakeCountsTheMinutesDown() {
    withAwake { awake, fake, _ in
        fake.canPost = false
        awake.start(minutes: 3)
        #expect(awake.minutesLeft == 3)
        for left in [2, 1, nil] {
            fake.now += awake.nextTick ?? 0
            awake.tick()
            #expect(awake.minutesLeft == left)
        }
    }
}

@MainActor @Test func keepAwakeDoesNotComeBackAfterRoundsQuits() {
    withAwake { awake, fake, defaults in
        awake.apps = ["app"]
        awake.moveMinutes = 9
        awake.start(minutes: nil)
        let restarted = KeepAwake(defaults: defaults, mac: fake.mac)
        restarted.tick()
        #expect(restarted.session.hold == nil)
        #expect(!restarted.hold.isOn)
        #expect(restarted.apps == ["app"])
        #expect(restarted.moveMinutes == 5)
    }
}

@MainActor @Test func keepAwakeMovesTheMouseEachIntervalWithNoInput() {
    withAwake { awake, fake, _ in
        awake.start(minutes: nil)
        fake.run(awake, to: 16)
        #expect(fake.moves == [5, 10, 15])
    }
}

@MainActor @Test func keepAwakeWaitsAFullIntervalAfterRealInput() {
    withAwake { awake, fake, _ in
        awake.start(minutes: nil)
        fake.run(awake, to: 3)
        fake.input()
        fake.run(awake, to: 7.9)
        #expect(fake.moves == [])
        fake.run(awake, to: 10)
        #expect(fake.moves == [8])
        // Input after a move counts too.
        fake.input()
        fake.run(awake, to: 16)
        #expect(fake.moves == [8, 15])
    }
}

@MainActor @Test func keepAwakeDoesNotMoveTheMouseWhileAButtonIsDown() {
    withAwake { awake, fake, _ in
        awake.start(minutes: nil)
        fake.buttonDown = true
        #expect(fake.run(awake, to: 6) < 20)
        #expect(fake.moves == [])
        fake.buttonDown = false
        fake.run(awake, to: 6.1)
        #expect(fake.moves.count == 1)
    }
}

@MainActor @Test func keepAwakeWithoutThePermissionDoesNotMoveOrLoop() {
    withAwake { awake, fake, _ in
        fake.canPost = false
        awake.start(minutes: nil)
        #expect(!awake.canMove)
        #expect(fake.run(awake, to: 60) <= 12)
        #expect(fake.moves == [])
        #expect(awake.hold.isOn)
        // The user gives the permission: the next tick sees it.
        fake.canPost = true
        fake.run(awake, to: 66)
        #expect(!fake.moves.isEmpty)
    }
}

@MainActor @Test func keepAwakeDoesNotLoopWhenMacOSDropsTheMove() {
    withAwake { awake, fake, _ in
        fake.drops = true
        awake.start(minutes: nil)
        #expect(fake.run(awake, to: 16) <= 3)
        #expect(fake.moves == [5, 10, 15])
    }
}

@MainActor @Test func keepAwakeSaysWhyTheMacIsAwake() {
    withAwake { awake, fake, _ in
        #expect(awake.status == nil)
        awake.start(minutes: nil)
        #expect(awake.status == "Awake until you stop it")
        #expect(awake.shortTime == nil)
        for (minutes, status, short) in [(42, "Awake, 42 min left", "42m"), (65, "Awake, 1 h 5 min left", "65m"),
                                         (99, "Awake, 1 h 39 min left", "99m"), (100, "Awake, 1 h 40 min left", "2h"), (300, "Awake, 5 h left", "5h")] {
            awake.start(minutes: minutes)
            #expect(awake.status == status)
            #expect(awake.shortTime == short)
        }
        awake.stop()
        // Apps that are not on this Mac show their bundle ids.
        fake.running = ["no.such.b", "no.such.a", "no.such.other"]
        awake.apps = ["no.such.a", "no.such.b"]
        #expect(awake.status == "Awake for no.such.a and no.such.b")
    }
}

@MainActor @Test func keepAwakeOtherTakesOnlyWholeMinutesInTheRange() {
    #expect(KeepAwake.minutes(from: " 60 ") == 60)
    #expect(KeepAwake.minutes(from: "1") == 1)
    #expect(KeepAwake.minutes(from: "1440") == 1440)
    for text in ["", "0", "1441", "-5", "1.5", "ten"] { #expect(KeepAwake.minutes(from: text) == nil) }
}
