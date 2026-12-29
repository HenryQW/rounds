import AppKit
import Testing
@testable import Rounds

@MainActor @Test func aBlackWindowCoversItsDisplayAndStaysOutOfCapture() {
    let main = CGDisplayBounds(CGMainDisplayID())
    // Never shown. The second is a display to the left of the main one, and lower.
    let left = CGRect(x: -1512, y: 200, width: 1512, height: 982)
    let window = BlackWindows.window(over: main), second = BlackWindows.window(over: left)
    #expect(!window.isVisible)
    #expect(window.frame == NSRect(origin: .zero, size: main.size))
    #expect(second.frame == NSRect(x: -1512, y: main.height - 1182, width: 1512, height: 982))
    // A display above the ones that AppKit knows.
    let above = window.frame.offsetBy(dx: 0, dy: 300)
    #expect(window.constrainFrameRect(above, to: NSScreen.main) == above)
    #expect(window.sharingType == .none)
    #expect(window.level.rawValue == Int(CGShieldingWindowLevel()))
    #expect(window.isOpaque && window.backgroundColor == .black && !window.hasShadow)
    #expect(window.ignoresMouseEvents && !window.canBecomeKey && !window.canBecomeMain)
    #expect(!window.canHide && !window.hidesOnDeactivate && !window.isReleasedWhenClosed)
    #expect(window.animationBehavior == .none)
    #expect(window.collectionBehavior == [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle])
}

/// Shows real windows of 40 pt for a moment.
@MainActor @Test func theWindowsFollowTheDisplays() async {
    _ = NSApplication.shared
    let black = BlackWindows()
    defer { black.cover([:]) }
    func covers(_ displays: [CGDirectDisplayID: CGRect]) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            black.cover(displays)
            try? await Task.sleep(for: .milliseconds(100))
            if black.covered(displays).count == displays.count { return true }
        }
        return false
    }
    func shown() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.level.rawValue == Int(CGShieldingWindowLevel()) } }
    let one = CGRect(x: 100, y: 100, width: 40, height: 40), two = CGRect(x: 200, y: 100, width: 40, height: 40)
    #expect(black.covered([1: one]) == [])
    #expect(await covers([1: one]))
    let first = shown()
    #expect(first.count == 1)
    // A new display gets a window, and the window of the other one stays.
    #expect(await covers([1: one, 2: two]))
    #expect(shown().count == 2 && first.allSatisfy(shown().contains))
    // A display that moved gets a new window.
    #expect(black.covered([1: two]) == [])
    #expect(await covers([1: two]))
    #expect(shown().count == 1)
    // A window that something else took off the screen comes back.
    shown().first?.orderOut(nil)
    let deadline = ContinuousClock.now + .seconds(5)
    while !black.covered([1: two]).isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    #expect(black.covered([1: two]) == [])
    #expect(await covers([1: two]))
    black.cover([:])
    #expect(shown().isEmpty)
}
