import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import RoundsCore
import Testing
@testable import Rounds

/// A Mac with one display. The lock only counts: no test locks the real one.
@MainActor private final class FakeMac {
    var now: TimeInterval = 1000
    var sessions: Set<Int>? = []
    var displays: [CGDirectDisplayID: CGRect]? = [1: CGRect(x: 0, y: 0, width: 40, height: 40)]
    /// Displays on which no window shows.
    var broken: Set<CGDirectDisplayID> = []
    var locked = false
    private(set) var black: Set<CGDirectDisplayID> = []
    private(set) var locks = 0, alerts = 0, shortcutOn = false

    var mac: DarkScreens.Mac {
        .init(sessions: { self.sessions }, displays: { self.displays }, cover: { self.black = Set($0.keys).subtracting(self.broken) },
              covered: { self.black.intersection($0.keys) }, isLocked: { self.locked }, lock: { self.locks += 1 }, tell: { self.alerts += 1 },
              setShortcut: { self.shortcutOn = $0 }, uptime: { self.now })
    }

    /// Runs each tick that `dark` asks for in the next `seconds`.
    func run(_ dark: DarkScreens, seconds: TimeInterval) {
        let end = now + seconds
        while let next = dark.nextTick, now + next <= end {
            now += next
            dark.tick()
        }
        now = end
    }
}

@MainActor private func withDark(follows: Bool = true, _ body: (DarkScreens, FakeMac, UserDefaults) throws -> Void) rethrows {
    let name = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())").path
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let fake = FakeMac(), dark = DarkScreens(defaults: defaults, mac: fake.mac)
    dark.followsSharing = follows
    defer {
        dark.followsSharing = false
        if dark.isDark { dark.toggle() }
    }
    try body(dark, fake, defaults)
}

@MainActor @Test func theScreensGoDarkAtAConnectAndStayDarkAfterIt() {
    withDark { dark, fake, _ in
        fake.run(dark, seconds: 5)
        #expect(!dark.isDark && fake.black == [])
        fake.sessions = [7]
        fake.run(dark, seconds: 1)
        #expect(dark.isDark && fake.black == [1])
        fake.sessions = []
        fake.run(dark, seconds: 60)
        #expect(dark.isDark && fake.black == [1])
        dark.toggle()
        #expect(!dark.isDark && fake.black == [])
        fake.sessions = [8]
        fake.run(dark, seconds: 1)
        #expect(dark.isDark && fake.black == [1])
    }
}

@MainActor @Test func theUserStartsAndEndsItWithNoSessionAndTheSwitchOff() {
    withDark(follows: false) { dark, fake, _ in
        #expect(dark.nextTick == nil)
        dark.toggle()
        #expect(dark.isDark && fake.black == [1])
        #expect(dark.nextTick == 1)
        dark.toggle()
        #expect(!dark.isDark && fake.black == [])
        #expect(dark.nextTick == nil)
    }
}

@MainActor @Test func anEndByTheUserHoldsInTheSameSessionAlsoAfterARelaunch() {
    withDark { dark, fake, defaults in
        fake.sessions = [7]
        dark.tick()
        dark.toggle()
        fake.run(dark, seconds: 10)
        #expect(!dark.isDark)
        let restarted = DarkScreens(defaults: defaults, mac: fake.mac)
        restarted.tick()
        #expect(!restarted.isDark)
        fake.sessions = [9]
        let again = DarkScreens(defaults: defaults, mac: fake.mac)
        again.tick()
        #expect(again.isDark && fake.black == [1])
        again.toggle()
    }
}

@MainActor @Test func anEndJustAfterAConnectThatNoTickSawHolds() {
    withDark { dark, fake, _ in
        dark.toggle()
        fake.sessions = [7]
        dark.toggle()
        #expect(!dark.isDark)
        fake.run(dark, seconds: 5)
        #expect(!dark.isDark && fake.black == [])
    }
}

@MainActor @Test func aSessionListThatCannotBeReadChangesNothing() {
    withDark { dark, fake, _ in
        fake.sessions = [7]
        dark.tick()
        dark.toggle()
        fake.sessions = nil
        fake.run(dark, seconds: 2)
        fake.sessions = [7]
        fake.run(dark, seconds: 2)
        #expect(!dark.isDark)
    }
}

@MainActor @Test func theBlackFollowsTheDisplays() {
    withDark(follows: false) { dark, fake, _ in
        dark.toggle()
        fake.displays?[2] = CGRect(x: 40, y: 0, width: 40, height: 40)
        fake.run(dark, seconds: 1)
        #expect(fake.black == [1, 2])
        fake.displays?[1] = nil
        fake.run(dark, seconds: 1)
        #expect(fake.black == [2])
        #expect(fake.locks == 0)
    }
}

@MainActor @Test func theScreensAreDarkAgainAfterARelaunch() {
    for follows in [true, false] {
        withDark(follows: follows) { dark, fake, defaults in
            dark.toggle()
            let other = FakeMac(), restarted = DarkScreens(defaults: defaults, mac: other.mac)
            #expect(restarted.followsSharing == follows)
            restarted.tick()
            #expect(restarted.isDark && other.black == [1])
            restarted.toggle()
        }
    }
}

@MainActor @Test func aDisplayThatStaysBareLocksTheMacOneTime() {
    for unreadable in [false, true] {
        withDark { dark, fake, _ in
            fake.sessions = [7]
            if unreadable { fake.displays = nil } else { fake.broken = [1] }
            dark.tick()
            #expect(dark.nextTick == 0.25)
            fake.run(dark, seconds: 1.9)
            #expect(fake.locks == 0 && dark.isDark)
            fake.run(dark, seconds: 0.5)
            #expect(fake.locks == 1 && fake.alerts == 1 && !dark.isDark)
            fake.run(dark, seconds: 60)
            #expect(fake.locks == 1 && fake.alerts == 1 && !dark.isDark)
        }
    }
}

@MainActor @Test func aBareDisplayThatRecoversDoesNotLock() {
    withDark(follows: false) { dark, fake, _ in
        for _ in 0..<3 {
            fake.broken = [1]
            if !dark.isDark { dark.toggle() }
            fake.run(dark, seconds: 1.5)
            fake.broken = []
            fake.run(dark, seconds: 1)
            #expect(dark.nextTick == 1)
        }
        #expect(dark.isDark && fake.locks == 0)
    }
}

@MainActor @Test func manyTicksAtTheSameMomentDoNotLock() {
    withDark(follows: false) { dark, fake, _ in
        fake.broken = [1]
        dark.toggle()
        for _ in 0..<50 {
            fake.now += 0.001
            dark.tick()
        }
        #expect(dark.isDark && fake.locks == 0)
        // Only the time was missing.
        fake.run(dark, seconds: 2.5)
        #expect(fake.locks == 1)
    }
}

@MainActor @Test func aLockedMacDoesNotLockAgain() {
    withDark(follows: false) { dark, fake, _ in
        (fake.broken, fake.locked) = ([1], true)
        dark.toggle()
        fake.run(dark, seconds: 30)
        #expect(dark.isDark && fake.locks == 0)
        // The time starts at the unlock.
        fake.locked = false
        fake.run(dark, seconds: 1.5)
        #expect(fake.locks == 0)
        fake.run(dark, seconds: 2)
        #expect(fake.locks == 1)
    }
}

@MainActor @Test func theSwitchOffKeepsTheDarkAndStartsNothing() {
    withDark { dark, fake, _ in
        fake.sessions = [7]
        dark.tick()
        dark.followsSharing = false
        #expect(dark.isDark && fake.black == [1])
        dark.toggle()
        fake.sessions = [8]
        fake.now += 5
        dark.tick()
        #expect(!dark.isDark && dark.nextTick == nil)
    }
}

@MainActor @Test func theShortcutIsOnOnlyWhileItIsNeeded() {
    withDark(follows: false) { dark, fake, _ in
        dark.tick()
        #expect(!fake.shortcutOn)
        dark.toggle()
        #expect(fake.shortcutOn)
        dark.toggle()
        #expect(!fake.shortcutOn)
        dark.followsSharing = true
        #expect(fake.shortcutOn)
        dark.followsSharing = false
        #expect(!fake.shortcutOn)
    }
}

@MainActor @Test func theHoldEndsAloneWhileKeepAwakeGoesOn() throws {
    func holds() throws -> Set<String> {
        var all: Unmanaged<CFDictionary>?
        try #require(IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess)
        let byProcess = try #require(all?.takeRetainedValue() as? [Int: [[String: Any]]])
        return Set((byProcess[Int(getpid())] ?? []).filter { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep }
            .compactMap { $0[kIOPMAssertionNameKey] as? String }.filter { $0.hasPrefix("Rounds: ") })
    }
    try withDark(follows: false) { (dark, _, defaults) throws in
        let input = UserInput(mac: .init(idle: { 0 }, uptime: { 0 }, postMove: {}))
        let awake = KeepAwake(defaults: defaults, mac: .init(now: { Date() }, running: { [] }, input: input, buttonDown: { false }, canPost: { false }))
        defer { awake.stop() }
        awake.start(minutes: nil)
        #expect(try holds() == ["Rounds: Keep Awake"])
        dark.toggle()
        #expect(try holds() == ["Rounds: Keep Awake", "Rounds: Dark Screens"])
        dark.toggle()
        #expect(try holds() == ["Rounds: Keep Awake"])
    }
}

/// With real time: the tick that it asks for comes.
@MainActor @Test func theNextTickFindsASession() async {
    let name = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())").path
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let fake = FakeMac(), dark = DarkScreens(defaults: defaults, mac: fake.mac)
    dark.followsSharing = true
    fake.sessions = [7]
    let deadline = ContinuousClock.now + .seconds(10)
    while !dark.isDark, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    #expect(dark.isDark)
    dark.followsSharing = false
    dark.toggle()
}

// MARK: Sessions

/// As macOS 27.0.1 gives them.
private func assertion(_ name: String, id: Int?) -> [String: Any] {
    var fields: [String: Any] = ["AssertName": name, "AssertType": "PreventSystemSleep", "AssertLevel": 255]
    fields["GlobalUniqueID"] = id
    return fields
}

@Test func onlyAnIncomingScreenSharingSessionCounts() {
    let names: [pid_t: String] = [10: "screensharingd", 11: "Screen Sharing", 12: "caffeinate"]
    func sessions(_ assertions: [Int: [[String: Any]]]) -> Set<Int> { DarkScreens.Mac.incomingSessions(assertions) { names[$0] ?? "" } }
    #expect(sessions([10: [assertion("Remote user is connected", id: 71), assertion("Remote user active", id: 72)]]) == [71])
    #expect(sessions([10: [assertion("Remote user is connected", id: 71), assertion("Remote user is connected", id: 73)]]) == [71, 73])
    #expect(sessions([10: [assertion("Remote user is connected", id: nil)]]) == [0])
    // Only from this Mac to another one.
    #expect(sessions([11: [assertion("Screen Sharing session", id: 74)], 12: [assertion("caffeinate", id: 75)]]) == [])
    #expect(sessions([12: [assertion("Remote user is connected", id: 76)]]) == [])
    #expect(sessions([:]) == [])
}

/// `screensharingd` runs as root, as launchd (process 1) does.
@Test func theNameOfARootProcessCanBeRead() {
    #expect(Processes.executableName(of: 1) == "launchd")
    #expect(Processes.executableName(of: getpid()) != "")
    #expect(Processes.executableName(of: -1) == "")
}
