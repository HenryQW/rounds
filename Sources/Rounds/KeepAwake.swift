import AppKit
import Observation
import RoundsCore

/// Stops the idle sleep of the Mac and its displays while it is on. Each feature makes its own hold with its own reason
/// (`pmset -g assertions` shows it), and macOS adds them up: the Mac can sleep when the last hold is off.
@MainActor
final class AwakeHold {
    private let reason: String
    private var activity: (any NSObjectProtocol)?

    init(_ reason: String) { self.reason = reason }

    var isOn: Bool {
        get { activity != nil }
        set {
            guard newValue != isOn else { return }
            if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            } else {
                activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: reason)
            }
        }
    }
}

/// Keep Awake (spec 5.9). `AwakeSession` decides if the Mac stays awake; this owns the hold, the timer and the settings, and
/// tells `UserInput` when to move the mouse. The session is never saved: it ends when Rounds quits.
@MainActor @Observable
final class KeepAwake {
    static let shared: KeepAwake = KeepAwake(mac: Demo.isOn ? .demo : .real)
    static let moveRange = 1...5
    /// The minutes that Other… takes.
    static let timeRange = 1...1440

    /// What it reads from and does to the Mac; a test gives its own.
    struct Mac {
        var now: @MainActor () -> Date
        var running: @MainActor () -> Set<String>
        var input: UserInput
        var buttonDown: @MainActor () -> Bool
        var canPost: @MainActor () -> Bool
    }

    private(set) var session = AwakeSession()
    private(set) var minutesLeft: Int?
    /// The selected apps that run now, also while they do not keep the Mac awake.
    private(set) var running: Set<String> = []
    /// macOS lets Rounds post the mouse move.
    private(set) var canMove = false
    /// The apps, by bundle id, that keep the Mac awake while they run.
    var apps: [String] {
        didSet {
            defaults.set(apps, forKey: "keepAwakeApps")
            tick()
        }
    }
    /// Minutes with no input before a mouse move.
    var moveMinutes: Int {
        didSet {
            let kept = Self.clamped(moveMinutes)
            guard kept == moveMinutes else { return moveMinutes = kept }
            defaults.set(kept, forKey: "keepAwakeMoveMinutes")
            tick()
        }
    }
    var addError: String?

    @ObservationIgnored let hold = AwakeHold("Rounds: Keep Awake")
    /// Seconds from the last tick to the next one; nil with no session.
    @ObservationIgnored private(set) var nextTick: TimeInterval?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var appsObserver: NSKeyValueObservation?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let mac: Mac

    init(defaults: UserDefaults = appDefaults, mac: Mac) {
        self.defaults = defaults
        self.mac = mac
        apps = defaults.stringArray(forKey: "keepAwakeApps") ?? []
        moveMinutes = Self.clamped(defaults.object(forKey: "keepAwakeMoveMinutes") as? Int ?? 5)
    }

    private static func clamped(_ minutes: Int) -> Int { min(max(minutes, moveRange.lowerBound), moveRange.upperBound) }

    /// Called once the app has finished launching.
    func start() {
        guard !Demo.isOn else { return }
        // Not the launch notifications: they leave out background apps.
        appsObserver = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    /// `nil`: until the user stops it.
    func start(minutes: Int?) {
        session.start(until: minutes.map { mac.now().addingTimeInterval(TimeInterval($0) * 60) })
        tick()
    }

    func stop() {
        session.stop()
        tick()
    }

    func add(_ urls: [URL]) {
        var ids = apps, unknown: [String] = []
        for url in urls {
            if let id = Bundle(url: url)?.bundleIdentifier {
                if !ids.contains(id) { ids.append(id) }
            } else {
                unknown.append(url.deletingPathExtension().lastPathComponent)
            }
        }
        addError = unknown.isEmpty ? nil : "Not added, because it has no bundle ID: " + unknown.joined(separator: ", ")
        if ids != apps { apps = ids }
    }

    /// Brings all up to date, makes the mouse move when it is due, and sets the time of the next tick.
    func tick() {
        timer?.cancel()
        (timer, nextTick) = (nil, nil)
        let now = mac.now()
        running = apps.isEmpty ? [] : mac.running().intersection(apps)
        session.update(now: now, running: running)
        hold.isOn = session.hold != nil && !Demo.isOn
        minutesLeft = session.minutesLeft(now: now)
        canMove = mac.canPost()
        guard let held = session.hold else { return }

        var next = moveIfDue()
        if case .until(let end) = held, let minutesLeft {
            // The next change of the minutes left; the last one is the end.
            next = min(next, end.timeIntervalSince(now) - TimeInterval(minutesLeft - 1) * 60)
        }
        nextTick = next
        timer = Task { [weak self] in
            // This clock goes on while the Mac sleeps, so an end that passed in that time applies at wake. With no
            // tolerance given, macOS ended a 1-minute session 4 s late.
            try? await Task.sleep(for: .seconds(next), tolerance: .seconds(1), clock: .continuous)
            if !Task.isCancelled { self?.tick() }
        }
    }

    // MARK: Mouse move

    /// Returns the seconds until the next check.
    private func moveIfDue() -> TimeInterval {
        let interval = TimeInterval(moveMinutes) * 60
        // The user can give the permission meanwhile.
        guard canMove else { return interval }
        let wait = MouseMove.wait(idle: mac.input.idle, sinceMove: mac.input.sinceMove, interval: interval)
        guard wait == 0 else { return wait }
        // A move now would be a drag.
        guard !mac.buttonDown() else { return 5 }
        mac.input.moveMouse()
        return interval
    }

    /// Only the button in Settings calls this: Rounds never asks at launch or at the start of a session.
    func askForAccess() {
        // The value of `kAXTrustedCheckOptionPrompt`, a global variable that Swift 6 does not let us read.
        guard !Demo.isOn, !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

extension KeepAwake.Mac {
    @MainActor static let real: Self = Self(
        now: { Date() },
        running: { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) },
        input: .shared,
        buttonDown: { NSEvent.pressedMouseButtons != 0 },
        // Not `CGPreflightPostEventAccess`: it keeps its first answer until Rounds quits. This one follows a change in System Settings.
        canPost: { AXIsProcessTrusted() })

    /// Demo mode reads nothing and does nothing: a selected app always runs, and there is no permission.
    @MainActor static let demo: Self = Self(now: { Date() }, running: { Set(KeepAwake.shared.apps) }, input: .shared, buttonDown: { false }, canPost: { false })
}

// MARK: Text

extension KeepAwake {
    /// What holds the Mac awake now. The page Keep Awake and its tab both read this, so they cannot differ.
    enum Holder: Equatable { case session(_ status: String), darkScreens }

    /// A session wins: its card has the Stop button. nil: the Mac can sleep.
    func holder(_ dark: DarkScreens) -> Holder? { status.map(Holder.session) ?? (dark.isDark ? .darkScreens : nil) }

    /// Why the session of Keep Awake holds the Mac, for the menu and VoiceOver; nil with no session.
    var status: String? {
        switch session.hold {
        case nil: return nil
        case .indefinite: return "Awake until you stop it"
        case .until:
            let minutes = minutesLeft ?? 0
            let (h, m) = (minutes / 60, minutes % 60)
            return "Awake, " + (h == 0 ? "\(m) min" : m == 0 ? "\(h) h" : "\(h) h \(m) min") + " left"
        case .apps(let ids):
            return "Awake for " + ids.map(Self.name).sorted().formatted(.list(type: .and).locale(Locale(identifier: "en")))
        }
    }

    /// The time under the cup on the pill (spec 5.9).
    var shortTime: String? {
        minutesLeft.map { $0 <= 99 ? "\($0)m" : "\(Int((Double($0) / 60).rounded()))h" }
    }

    static func url(of id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

    /// The app's name, or its bundle id when it is gone from the Mac.
    static func name(of id: String) -> String { url(of: id)?.deletingPathExtension().lastPathComponent ?? id }

    /// The minutes typed in Other…; nil when they are not a whole number in the range.
    static func minutes(from text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).flatMap { timeRange.contains($0) ? $0 : nil }
    }
}
