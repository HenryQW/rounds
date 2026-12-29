import AppKit
import IOKit.pwr_mgt
import Observation
import RoundsCore

/// Dark Screens (spec 5.10). `DarkState` decides if the screens are dark; this owns the switch, the saved state, the hold,
/// the timer and the check that each display is black. The state is saved, so the screens are dark again after a restart.
@MainActor @Observable
final class DarkScreens {
    static let shared = DarkScreens(mac: Demo.isOn ? .demo : .real)

    /// What it reads from and does to the Mac; a test gives its own.
    struct Mac {
        /// The ids of the incoming Screen Sharing sessions; nil when macOS did not answer.
        var sessions: @MainActor () -> Set<Int>?
        /// The active displays, from the top left of the main one; nil when macOS did not answer.
        var displays: @MainActor () -> [CGDirectDisplayID: CGRect]?
        /// Makes these displays black, and no other.
        var cover: @MainActor ([CGDirectDisplayID: CGRect]) -> Void
        var covered: @MainActor ([CGDirectDisplayID: CGRect]) -> Set<CGDirectDisplayID>
        var isLocked: @MainActor () -> Bool
        /// False when macOS refused, so only the displays go to sleep.
        var lock: @MainActor () -> Bool
        /// Tells the user that a display stayed bare.
        var tell: @MainActor (_ locked: Bool) -> Void
        var setShortcut: @MainActor (_ on: Bool) -> Void
        var uptime: @MainActor () -> TimeInterval
    }

    private(set) var state: DarkState {
        didSet { defaults.set(try? JSONEncoder().encode(state), forKey: "darkScreens") }
    }
    /// The switch: a new incoming session makes the screens dark.
    var followsSharing: Bool {
        didSet {
            defaults.set(followsSharing, forKey: "darkScreensFollowSharing")
            tick()
        }
    }
    var isDark: Bool { state.isDark }

    @ObservationIgnored let hold = AwakeHold("Rounds: Dark Screens")
    /// Seconds from the last tick to the next one; nil while the switch is off and the screens are not dark.
    @ObservationIgnored private(set) var nextTick: TimeInterval?
    /// The displays at the last tick that could read them: one with other bounds now had no try yet.
    @ObservationIgnored private var tried: [CGDirectDisplayID: CGRect] = [:]
    @ObservationIgnored private var lastTick: TimeInterval = 0
    /// Seconds of failed tries since each display was black.
    @ObservationIgnored private var bareFor: TimeInterval = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var appsObserver: NSKeyValueObservation?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let mac: Mac

    init(defaults: UserDefaults = appDefaults, mac: Mac) {
        self.defaults = defaults
        self.mac = mac
        followsSharing = defaults.bool(forKey: "darkScreensFollowSharing")
        state = defaults.data(forKey: "darkScreens").flatMap { try? JSONDecoder().decode(DarkState.self, from: $0) } ?? DarkState()
    }

    /// Called before the app makes its first window, so the screens are dark again as early as possible after a restart.
    func start() {
        guard !Demo.isOn else { return }
        HotkeyManager.darkScreens.onPress = { [weak self] in self?.toggle() }
        // The Screen Sharing agent starts at each connect, so this finds one before the next tick.
        appsObserver = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.tick() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
                               (workspace, NSWorkspace.screensDidWakeNotification), (workspace, NSWorkspace.didWakeNotification),
                               (workspace, NSWorkspace.activeSpaceDidChangeNotification), (workspace, NSWorkspace.sessionDidBecomeActiveNotification)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        tick()
    }

    func toggle() {
        let dark = !isDark
        // First, so that a session that no tick saw yet does not undo an end.
        updateSessions()
        change { $0.set(dark: dark) }
        tick()
    }

    private func updateSessions() {
        guard followsSharing, let sessions = mac.sessions() else { return }
        change { $0.update(sessions: sessions) }
    }

    /// A tick with no change must not save, or draw the pill again.
    private func change(_ body: (inout DarkState) -> Void) {
        var new = state
        body(&new)
        if new != state { state = new }
    }

    /// It can run at any time, and again.
    func tick() {
        timer?.cancel()
        (timer, nextTick) = (nil, nil)
        updateSessions()
        hold.isOn = isDark && !Demo.isOn
        // Only while it is needed, so that other apps can have the keys.
        mac.setShortcut(followsSharing || isDark)
        let displays = isDark ? mac.displays() : [:]
        if let displays { mac.cover(displays) }

        // nil: macOS does not name the displays, so they count as bare.
        let bare = isDark && !mac.isLocked() ? displays.map { all in all.filter { [covered = mac.covered(all)] in !covered.contains($0.key) } } : [:]
        let failed = bare.map { $0.contains { tried[$0.key] == $0.value } } ?? true
        let now = mac.uptime()
        // A late tick counts as one tick: Rounds did not try in the time before it.
        if failed { bareFor += min(now - lastTick, 0.3) } else if bare?.isEmpty == true { bareFor = 0 }
        lastTick = now
        if let displays { tried = displays }
        if bareFor >= 2 { return giveUp() }

        guard followsSharing || isDark else { return }
        let next = bare?.isEmpty == true ? 1 : 0.25
        nextTick = next
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next), tolerance: .seconds(next / 5), clock: .continuous)
            if !Task.isCancelled { self?.tick() }
        }
    }

    /// A display stays bare, so only the lock screen hides it. Dark goes off, because Rounds would lock the Mac again after
    /// each unlock.
    private func giveUp() {
        let locked = mac.lock()
        change { $0.set(dark: false) }
        tick()
        mac.tell(locked)
    }
}

extension DarkScreens.Mac {
    @MainActor private static let windows = BlackWindows()

    @MainActor static let real: Self = Self(
        sessions: {
            var all: Unmanaged<CFDictionary>?
            guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess,
                  let assertions = all?.takeRetainedValue() as? [Int: [[String: Any]]] else { return nil }
            return incomingSessions(assertions, name: Processes.executableName)
        },
        // Not `NSScreen`, which can be late after a change.
        displays: {
            var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
            guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
            return Dictionary(uniqueKeysWithValues: ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) })
        },
        cover: { windows.cover($0) },
        covered: { windows.covered($0) },
        isLocked: {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return session?["CGSSessionScreenIsLocked"] as? Bool == true || session?[kCGSessionOnConsoleKey] as? Bool == false
        },
        lock: lockScreen,
        tell: { locked in
            // The run loop starts it: a modal session inside a job of the main queue holds all later jobs.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = "Screens Are Not Dark"
                    alert.informativeText = "Rounds could not cover every display, so it "
                        + (locked ? "locked the Mac" : "put the displays to sleep. It could not lock the Mac,") + " and ended Dark Screens."
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        },
        setShortcut: { HotkeyManager.darkScreens.isOn = $0 },
        uptime: { ProcessInfo.processInfo.systemUptime })

    @MainActor static let demo: Self = Self(sessions: { nil }, displays: { [:] }, cover: { _ in }, covered: { _ in [] }, isLocked: { false },
                                            lock: { true }, tell: { _ in }, setShortcut: { _ in }, uptime: { 0 })

    /// `screensharingd` holds this assertion for a connection to this Mac, not for one from this Mac (spec 5.10).
    static func incomingSessions(_ assertions: [Int: [[String: Any]]], name: (pid_t) -> String) -> Set<Int> {
        Set(assertions.flatMap { pid, list in
            let connected = list.filter { $0[kIOPMAssertionNameKey] as? String == "Remote user is connected" }
            guard !connected.isEmpty, name(pid_t(pid)) == "screensharingd" else { return [Int]() }
            // With no id, a connect after a disconnect is still new.
            return connected.map { $0["GlobalUniqueID"] as? Int ?? 0 }
        })
    }

    private static func lockScreen() -> Bool {
        // `SACLockScreenImmediate` is private: macOS has no public call that locks at once. `CGSession -suspend` is gone,
        // and display sleep locks only when System Settings asks for the password at once, so it is the fallback.
        typealias Lock = @convention(c) () -> Int32
        if let library = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
           let symbol = dlsym(library, "SACLockScreenImmediate"), unsafeBitCast(symbol, to: Lock.self)() == 0 { return true }
        log.error("SACLockScreenImmediate did not lock the Mac; the displays go to sleep")
        do {
            try Process.run(URL(filePath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
        } catch {
            log.error("pmset did not start: \(error.localizedDescription)")
        }
        return false
    }
}

/// One black window on each display that must be dark. All rectangles are those of Core Graphics: from the top left of the
/// main display.
@MainActor
final class BlackWindows {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    /// A new window can be missing from the list of the window server for some milliseconds, so a check at once can fail.
    func cover(_ displays: [CGDirectDisplayID: CGRect]) {
        let kept = covered(displays)
        let old = windows.filter { !kept.contains($0.key) }
        for (id, bounds) in displays where !kept.contains(id) {
            let window = Self.window(over: bounds)
            window.orderFrontRegardless()
            windows[id] = window
        }
        for (id, window) in old {
            if displays[id] == nil { windows[id] = nil }
            window.close()
        }
    }

    /// The covered displays, as the window server shows them.
    func covered(_ displays: [CGDirectDisplayID: CGRect]) -> Set<CGDirectDisplayID> {
        Set(displays.filter { id, bounds in
            guard let window = windows[id], window.windowNumber > 0,
                  let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]])?.first,
                  info[kCGWindowIsOnscreen as String] as? Bool == true, let shown = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: shown) else { return false }
            return frame.contains(bounds)
        }.keys)
    }

    static func window(over bounds: CGRect) -> NSWindow {
        let frame = NSRect(x: bounds.minX, y: CGDisplayBounds(CGMainDisplayID()).height - bounds.maxY, width: bounds.width, height: bounds.height)
        let window = BlackWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        // Opaque is safe: macOS does not count a window that capture leaves out as one that hides the windows behind it
        // (measured on 27.0.1), so a browser goes on drawing for the remote view.
        window.sharingType = .none
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        // Else ⌘H of Rounds lights up the screens.
        window.canHide = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return window
    }

    private final class BlackWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        /// AppKit moves windows of a lower level onto the screens it knows, which can be late after a display change. On
        /// 27.0.1 it leaves this level alone, but no document says so.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}
