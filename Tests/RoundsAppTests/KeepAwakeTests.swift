import AppKit
import Foundation
import IOKit.pwr_mgt
import RoundsCore
import RoundsUI
import SwiftUI
import TestDefaults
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

    /// How far the user moved the system clock.
    var clockShift: TimeInterval = 0
    private(set) var ticks = 0

    func input() { lastInput = now }

    private(set) lazy var userInput = UserInput(mac: .init(
        idle: { self.now.timeIntervalSince(self.lastInput) },
        uptime: { self.now.timeIntervalSince(self.start) },
        postMove: {
            self.moves.append(self.now.timeIntervalSince(self.start) / 60)
            if !self.drops { self.lastInput = self.now }
        }))

    var mac: KeepAwake.Mac {
        .init(now: { self.now + self.clockShift }, running: { self.running }, input: userInput,
              buttonDown: { self.buttonDown }, canPost: { self.ticks += 1; return self.canPost })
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
    let defaults = MemoryDefaults()
    let fake = FakeMac()
    let awake = KeepAwake(defaults: defaults, mac: fake.mac)
    defer { awake.apps = []; awake.stop() }
    try body(awake, fake, defaults)
}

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
        awake.start(minutes: nil)
        awake.moveMinutes = 0
        #expect(awake.moveMinutes == 1)
        #expect(awake.nextTick == 60)
        let restarted = KeepAwake(defaults: defaults, mac: fake.mac)
        restarted.tick()
        #expect(restarted.session.hold == nil)
        #expect(!restarted.hold.isOn)
        #expect(restarted.apps == ["app"])
        #expect(restarted.moveMinutes == 1)
        awake.moveMinutes = 4
        #expect(KeepAwake(defaults: defaults, mac: fake.mac).moveMinutes == 4)
        defaults.set(-3, forKey: "keepAwakeMoveMinutes")
        #expect(KeepAwake(defaults: defaults, mac: fake.mac).moveMinutes == 1)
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
        fake.canPost = true
        fake.run(awake, to: 66)
        let moves = fake.moves.count
        #expect(moves > 0)
        fake.canPost = false
        fake.run(awake, to: 80)
        #expect(!awake.canMove)
        #expect(fake.moves.count == moves)
    }
}

@MainActor @Test func keepAwakeMovesTheMouseAfterTheClockIsSetBack() {
    withAwake { awake, fake, _ in
        awake.start(minutes: nil)
        fake.run(awake, to: 6)
        fake.clockShift = -3600
        fake.run(awake, to: 16)
        #expect(fake.moves == [5, 10, 15])
    }
}

/// The remote messages of Rounds go out while the user is away (spec 2.9), also when the mouse move is as frequent as that time.
@MainActor @Test(arguments: [(1, 2), (2, 2), (5, 5), (5, 2)])
func theMouseMoveDoesNotHoldBackTheRemoteMessages(move: Int, away: Int) throws {
    func event(_ id: String) throws -> SessionRow {
        let fields: [String: Any] = ["sessionId": id, "cwd": "/repo", "title": id, "isArchived": false, "lastActivityAt": 0]
        return SessionRow(session: try DesktopSession(json: JSONSerialization.data(withJSONObject: fields)),
                          status: SessionStatus(.needsInput, "", since: .distantPast))
    }
    // Minutes from the start. The user is there at 0 and at 12.5, between two moves.
    let events = [(at: 0.5, row: try event("first")), (at: 10.5, row: try event("while away")), (at: 13, row: try event("after input"))]
    try withAwake { awake, fake, _ in
        let kept = appDefaults.object(forKey: "pushAwayMinutes")
        defer { appDefaults.set(kept, forKey: "pushAwayMinutes") }
        let store = PushStore(input: fake.userInput)
        store.awayMinutes = away
        awake.moveMinutes = move
        awake.start(minutes: nil)
        var sent: [String: Double] = [:]
        for step in 0...(20 * 12) {
            let minute = Double(step) / 12
            fake.run(awake, to: minute)
            if minute == 12.5 { fake.input() }
            for row in store.due(events.filter { $0.at <= minute }.map(\.row)) { sent[row.title] = minute }
        }
        #expect(sent == ["first": Double(away), "while away": 10.5, "after input": 12.5 + Double(away)])
        #expect(fake.moves.count >= 3)
    }
}

/// With real time: the tick that `KeepAwake` asks for comes, and the one that a newer tick replaced does not.
@MainActor @Test func keepAwakeTicksOnceWhenTheTimeComes() async {
    let defaults = MemoryDefaults()
    let fake = FakeMac(), awake = KeepAwake(defaults: defaults, mac: fake.mac)
    defer { awake.stop() }
    awake.start(minutes: 2)
    fake.now += 59.8
    awake.tick()
    awake.tick()
    let before = fake.ticks
    fake.now += 1
    let deadline = ContinuousClock.now + .seconds(10)
    while fake.ticks == before, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    // The replaced tick had the same time and a tolerance of 1 s.
    try? await Task.sleep(for: .seconds(1.5))
    #expect(fake.ticks == before + 1)
    #expect(awake.minutesLeft == 1)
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

/// The tab over the page Keep Awake and its first card, as the Rounds window has them.
private struct AwakePage: View {
    let awake: KeepAwake, dark: DarkScreens
    var body: some View {
        VStack {
            PageTabs("This Mac", [SettingsPage.awake, .dark].map { $0.tab(awake: awake, dark: dark) }, selection: .constant(.awake))
            Form { KeepAwakeSettings(awake: awake, dark: dark, state: SettingsState(defaults: MemoryDefaults(), houseRules: true)) }
        }
    }
}

@MainActor @Test func theTabAndTheCardOfKeepAwakeAgreeWhileThePageIsOpen() {
    withAwake { awake, _, _ in
        let dark = DarkScreens(defaults: MemoryDefaults(), mac: .init(
            sessions: { [] }, displays: { [:] }, cover: { _ in }, covered: { _ in [] }, isLocked: { false }, lock: { true }, tell: { _ in }, setShortcut: { _ in }, uptime: { 0 }))
        defer { if dark.isDark { dark.toggle() } }
        let window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: 700, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AwakePage(awake: awake, dark: dark))
        window.contentView = host
        defer { window.contentView = nil }
        Element.turnOn()
        @MainActor func expect(_ tab: String, _ card: String, _ step: String) {
            RunLoop.main.run(until: Date() + 0.2)
            host.layoutSubtreeIfNeeded()
            let words = Element(object: host).all.map { $0.label + $0.text }
            #expect(words.contains { $0.contains("Keep Awake: \(tab)") } && words.contains { $0.contains(card) }, "\(step): \(words)")
        }
        expect("Off", "The Mac can sleep", "none")
        dark.toggle()
        expect("On", "Awake while the screens are dark", "dark screens only")
        awake.start(minutes: nil)
        expect("On", "Awake until you stop it", "both")
        dark.toggle()
        expect("On", "Awake until you stop it", "a session only")
        awake.stop()
        expect("Off", "The Mac can sleep", "none again")
    }
}
