import AppKit
import RoundsCore
import Observation
import SwiftUI

/// Which screen edge the session window slides out from (spec 5.7). The pill is the app's only entry point, so it is
/// always at one edge.
enum DrawerEdge: String, CaseIterable {
    case left, right

    var label: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        }
    }
}

@MainActor @Observable
final class DrawerSettings {
    static let shared = DrawerSettings()
    /// The allowed wait before the window slides back, in seconds.
    static let delayRange: ClosedRange<Double> = 0...5

    var edge = DrawerEdge(rawValue: appDefaults.string(forKey: "drawerEdge") ?? "") ?? .right {
        didSet { appDefaults.set(edge.rawValue, forKey: "drawerEdge") }
    }
    /// Seconds without focus before the window slides back.
    var delay = appDefaults.object(forKey: "drawerDelay") as? Double ?? 0.25 {
        didSet { appDefaults.set(delay, forKey: "drawerDelay") }
    }
    /// Displays the user unchecked (`DisplayInfo.id`); every other display, also one connected later, shows a pill.
    var displaysOff = Set(appDefaults.stringArray(forKey: "pillDisplaysOff") ?? []) {
        didSet { appDefaults.set(Array(displaysOff), forKey: "pillDisplaysOff") }
    }
    /// Where the pill's centre sits along the edge, as a part of the visible height from the bottom; ⌘-drag sets it.
    var pillPosition = appDefaults.object(forKey: "pillPosition") as? Double ?? 0.5 {
        didSet { appDefaults.set(pillPosition, forKey: "pillPosition") }
    }
    /// Clicks on a row that open its session in its app: 1 or 2.
    var openClicks = appDefaults.object(forKey: "openClicks") as? Int ?? 2 {
        didSet { appDefaults.set(openClicks, forKey: "openClicks") }
    }
    /// The connected displays, for Settings; the drawer refreshes them when the screens change.
    var displays: [DisplayInfo] = []
}

extension NSScreen {
    /// The display's UUID (stable across restarts and reconnects), its name, and whether it is the built-in one.
    var displayInfo: DisplayInfo {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        let uuid = CGDisplayCreateUUIDFromDisplayID(number).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        return DisplayInfo(id: uuid ?? "\(number)", name: localizedName, builtIn: CGDisplayIsBuiltin(number) != 0)
    }
}

/// The session window as a drawer at a screen edge: a small glass pill stays at the middle of that edge of each chosen
/// display; a click or a hover slides the window out on that display, the full height of its visible frame; when the
/// pointer leaves the window or another app takes focus, the window slides back after the set time and the pills show
/// again.
@MainActor
final class EdgeDrawer {
    static let shared = EdgeDrawer()
    private let settings = DrawerSettings.shared
    /// One pill per display that shows it, by `DisplayInfo.id`.
    private var pills: [String: NSPanel] = [:]
    /// The frame each pill has, or goes to in a spring, by `DisplayInfo.id`.
    private var pillFrames: [String: NSRect] = [:]
    /// The display the window is on, or slides out on next (the pill the user used).
    private var screen: NSScreen?
    /// The slide back that waits for the set time; a return to the app cancels it.
    private var pendingClose: Task<Void, Never>?
    private var isPreview = false
    private var pendingPreview: Task<Void, Never>?
    /// Counts slides, so a slide that a newer one interrupted does not finish (hide the pill or the window).
    private var slides = 0
    /// True while the window slides in: a new height then aims the slide again (`fit`), with no second animation.
    private var sliding = false
    /// Checks the pointer while the drawer is open; `pointerEntered` arms it, `pointerLeftAt` times the slide back.
    private var pointerTimer: Timer?
    private var pointerEntered = false, pointerLeftAt: Date?
    /// A menu from the window (right-click) is outside its frame but still part of it.
    private var menuOpen = false
    /// The pill grows while a session needs input.
    /// The attention panel is larger than the pill: `EdgePill.peek` for the peek, `EdgePill.ripple` for the ring.
    private static let pillSize = NSSize(width: EdgePill.width, height: EdgePill.height),
                       attentionSize = NSSize(width: EdgePill.width + EdgePill.peek + EdgePill.ripple, height: EdgePill.height + 2 * EdgePill.ripple)
    /// Opening: a SwiftUI spring with a slight bounce, run on the window through AppKit's bridge; it overshoots by a
    /// few points and settles. Closing: an ease-in that leaves the screen at full speed (a spring's slow tail would leave a strip
    /// of window at the edge until it settled).
    private static let opening = Animation.spring(duration: 0.45, bounce: 0.25), closing = Animation.easeIn(duration: 0.22)

    /// Called once the app has finished launching (windows cannot be made in `App.init`).
    func start() {
        let actions: [(Notification.Name, @MainActor @Sendable (EdgeDrawer) -> Void)] = [
            (NSApplication.didResignActiveNotification, { $0.closeLater() }),
            (NSApplication.didBecomeActiveNotification, { $0.pendingClose?.cancel() }),
            // A menu (a mark's menu, a row's right-click menu) also closes the hover card, or stops one that waits.
            (NSMenu.didBeginTrackingNotification, { $0.menuOpen = true; $0.pendingPreview?.cancel(); HoverCard.shared.close() }),
            (NSMenu.didEndTrackingNotification, { $0.menuOpen = false }),
            (NSApplication.didChangeScreenParametersNotification, { $0.apply() }),
        ]
        for (name, action) in actions {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        observe()
    }

    /// Puts a pill at the chosen place along the edge of each chosen display, at its size for the current state, and shows the
    /// pills while the window is hidden. A size change while a pill shows grows or shrinks it with a spring. An open
    /// window follows the edge, and moves to a display with a pill when its display has none.
    func apply() {
        let screens = NSScreen.screens
        let infos = screens.map(\.displayInfo)
        if settings.displays != infos { settings.displays = infos }
        let chosen = Set(pillDisplays(infos, off: settings.displaysOff).map(\.id))
        for (id, pill) in pills where !chosen.contains(id) {
            pill.orderOut(nil)
            pills[id] = nil
            pillFrames[id] = nil
        }
        let size = AppModel.shared.ringing ? Self.attentionSize : Self.pillSize
        let windowShown = PanelController.shared.panel?.isVisible == true
        for (screen, info) in zip(screens, infos) where chosen.contains(info.id) {
            let pill = pills[info.id] ?? makePill(display: info.id)
            pills[info.id] = pill
            let visible = screen.visibleFrame
            let frame = NSRect(x: settings.edge == .right ? visible.maxX - size.width : visible.minX,
                               y: Self.pillY(settings.pillPosition, height: size.height, in: visible), width: size.width, height: size.height)
            // The frame the last apply set, not `pill.frame`: during a spring that is still the start, so a change back
            // within the spring would be lost.
            let last = pillFrames[info.id] ?? pill.frame
            if last != frame {
                pillFrames[info.id] = frame
                if pill.isVisible, last.size != frame.size, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    NSAnimationContext.animate(.spring(duration: 0.6, bounce: 0.25)) { pill.animator().setFrame(frame, display: true) }
                } else {
                    pill.setFrame(frame, display: false)
                }
            }
            if windowShown {
                pill.orderOut(nil)
            } else {
                pill.alphaValue = 1
                pill.orderFrontRegardless()
            }
        }
        if let screen, windowShown {
            let id = screen.displayInfo.id
            self.screen = pills[id] == nil ? shortcutScreen() : NSScreen.screens.first { $0.displayInfo.id == id }
            fit()
        }
    }

    private func observe() {
        withObservationTracking {
            _ = settings.edge
            _ = settings.displaysOff
            _ = settings.pillPosition
            _ = AppModel.shared.ringing
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.apply()
                self?.observe()
            }
        }
        apply()
    }

    private func makePill(display: String) -> NSPanel {
        let pill = NSPanel(contentRect: NSRect(origin: .zero, size: Self.pillSize), styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: true)
        pill.level = .statusBar
        pill.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        pill.isOpaque = false
        pill.backgroundColor = .clear
        pill.hasShadow = false
        pill.contentView = NSHostingView(rootView: EdgePill(model: AppModel.shared,
                                                            open: { [weak self] in self?.open(display: display) },
                                                            hover: { [weak self] inside in self?.hover(display: display, inside: inside) },
                                                            drag: { [weak self] ended in self?.drag(display: display, ended: ended) }))
        return pill
    }

    /// The pill's bottom for a centre at `position` (a part of the visible height), kept inside the visible frame.
    private static func pillY(_ position: Double, height: CGFloat, in visible: NSRect) -> CGFloat {
        min(max(visible.minY + visible.height * position - height / 2, visible.minY), visible.maxY - height)
    }

    /// ⌘-drag: the pill follows the pointer along the edge; at the end, every pill takes the new place.
    private func drag(display: String, ended: Bool) {
        guard let pill = pills[display], let visible = NSScreen.screens.first(where: { $0.displayInfo.id == display })?.visibleFrame
        else { return }
        let position = min(max((NSEvent.mouseLocation.y - visible.minY) / visible.height, 0), 1)
        if ended {
            settings.pillPosition = position
        } else {
            pill.setFrameOrigin(NSPoint(x: pill.frame.minX, y: Self.pillY(position, height: pill.frame.height, in: visible)))
            // `apply` compares with the frame it last set, so a drag that ends where it started still puts the pill back.
            pillFrames[display] = pill.frame
        }
    }

    private func hover(display: String, inside: Bool) {
        pendingPreview?.cancel()
        guard inside, !menuOpen, !PanelController.shared.state.shown else { return }
        // Leave time for the pill's click or context menu before showing a preview.
        pendingPreview = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, !NSEvent.modifierFlags.contains(.command) else { return }
            open(display: display, preview: true)
        }
    }

    private func open(display: String, preview: Bool = false) {
        pendingPreview?.cancel()
        let displayScreen = NSScreen.screens.first { $0.displayInfo.id == display }
        PanelController.shared.show(on: displayScreen, preview: preview)
    }

    /// Where the window slides out when no pill chose it (the shortcut): the display under the pointer if it has a
    /// pill, else the first display with a pill.
    private func shortcutScreen() -> NSScreen? {
        let withPill = NSScreen.screens.filter { pills[$0.displayInfo.id] != nil }
        return withPill.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? withPill.first ?? NSScreen.screens.first
    }

    /// Puts the window at the edge, as tall as its rows, sliding in from off the screen when hidden.
    func present(_ window: NSWindow, on display: NSScreen?, preview: Bool) {
        pendingClose?.cancel()
        guard let screen = display ?? screen ?? shortcutScreen() else { return }
        let alreadyOnScreen = self.screen == screen && window.isVisible
        self.screen = screen
        isPreview = preview
        watchPointer(window, entered: preview)
        slideIn(window, on: screen, alreadyOnScreen: alreadyOnScreen)
    }

    func didBecomeKey() {
        isPreview = false
    }

    private func slideIn(_ window: NSWindow, on screen: NSScreen, alreadyOnScreen: Bool) {
        // SwiftUI lays out every row now, also in a hidden window, so the slide starts at the right height.
        window.contentView?.layoutSubtreeIfNeeded()
        let target = fittedFrame(window, on: screen)
        // An open window of the same size stays (`fit` keeps it at the target), and a slide on its way there goes on: a
        // fit, a second hover on the fading pill or a click just after the hover started the slide again.
        if alreadyOnScreen, target.size == window.frame.size { return }
        frameLog.debug("slideIn h=\(window.frame.height) -> \(target.height) visible=\(window.isVisible) content=\(PanelController.shared.state.contentHeight)")
        slides += 1
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            sliding = false
            window.setFrame(target, display: true)
            window.alphaValue = 1
            window.orderFrontRegardless()
            for pill in pills.values { pill.orderOut(nil); pill.alphaValue = 1 }
            return
        }
        let start = hidden(target, on: screen)
        if !window.isVisible {
            window.setFrame(start.frame, display: false)
            window.alphaValue = start.fade ? 0 : 1
        } else {
            // The size changes at once and the spring below moves the window only (no animation ever changes the
            // height): an animated height resizes the window on every frame, and each resize draws the toolbar again.
            window.setFrame(NSRect(origin: NSPoint(x: window.frame.minX, y: target.minY), size: target.size), display: true)
        }
        window.orderFrontRegardless()
        sliding = true
        let slide = slides
        // The pills fade while the window comes out of the edge, so the edge is never empty.
        NSAnimationContext.animate(Self.opening) {
            window.animator().setFrameOrigin(target.origin)
            window.animator().alphaValue = 1
            for pill in pills.values { pill.animator().alphaValue = 0 }
        } completion: { [weak self] in
            guard let self, slide == slides else { return }
            sliding = false
            for pill in pills.values {
                pill.orderOut(nil)
                pill.alphaValue = 1
            }
        }
    }

    /// Fits the open window to its content in one step (no animation, see `slideIn`): the list calls it when its height changes,
    /// and `apply` when the edge or the displays change.
    /// One fit for the layout passes of one change: the bars above and below the list (the filter bar, the Another
    /// round? banner) take their height a pass after the list, and a fit for each pass resized the window twice.
    func fitSoon() {
        guard !fitPending else { return }
        fitPending = true
        DispatchQueue.main.async { [weak self] in
            self?.fitPending = false
            self?.fit()
        }
    }
    private var fitPending = false

    func fit() {
        guard let window = PanelController.shared.panel, window.isVisible, let screen else { return }
        let target = fittedFrame(window, on: screen, keepTop: !sliding)
        guard target != window.frame else { return }
        frameLog.debug("fit h=\(window.frame.height) -> \(target.height) sliding=\(self.sliding)")
        if sliding { return slideIn(window, on: screen, alreadyOnScreen: true) }
        window.setFrame(target, display: true)
    }

    /// The window's frame at the edge: the list's rows plus the search, filters and bottom bar around them (the
    /// content height from SwiftUI layout), from `minHeight` up to the visible frame, and kept inside the visible frame
    /// (spec 5.7). A window that slides in is centred on the pill; an open one (`keepTop`) keeps its top edge and changes
    /// size at the bottom, so a shorter list does not move the rows, or the window away from the pointer (2026-10-30).
    private func fittedFrame(_ window: NSWindow, on screen: NSScreen, keepTop: Bool = false) -> NSRect {
        let visible = screen.visibleFrame, width = min(window.frame.width, visible.width)
        // Whole points, as AppKit sets them, so a fitted frame compares equal to the window's.
        let height = min(max(PanelController.shared.state.contentHeight, Self.minHeight), visible.height).rounded()
        let atMax = height >= visible.height
        if PanelController.shared.state.windowAtMaxHeight != atMax { PanelController.shared.state.windowAtMaxHeight = atMax }
        let top = keepTop ? window.frame.maxY : visible.minY + visible.height * settings.pillPosition + height / 2
        let y = min(max(top - height, visible.minY), visible.maxY - height)
        return NSRect(x: settings.edge == .right ? visible.maxX - width : visible.minX, y: y, width: width, height: height)
    }

    /// The window's only minimum height, also for a resize by hand (`makePanel`): a higher content minimum would push a
    /// fitted window back up, and the fit and AppKit would resize it in turns.
    static let minHeight: CGFloat = 300

    private func endPresentation() {
        slides += 1
        sliding = false
        isPreview = false
        screen = nil
        pendingPreview?.cancel()
        pendingClose?.cancel()
        pointerTimer?.invalidate()
        pointerTimer = nil
    }

    func windowWillClose() {
        endPresentation()
        // AppKit removes the window after its delegate returns.
        DispatchQueue.main.async { self.apply() }
    }

    /// Slides the window back into the edge while the pills fade in; then hides the window.
    func slideOut(_ window: NSWindow) {
        guard let screen = screen ?? shortcutScreen() else { return }
        endPresentation()
        let slide = slides
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.orderOut(nil)
            window.alphaValue = 1
            apply()
            return
        }
        apply()
        for pill in pills.values where !pill.isVisible {
            pill.alphaValue = 0
            pill.orderFrontRegardless()
        }
        let end = hidden(window.frame, on: screen)
        NSAnimationContext.animate(Self.closing) {
            window.animator().setFrame(end.frame, display: true)
            if end.fade { window.animator().alphaValue = 0 }
            for pill in pills.values { pill.animator().alphaValue = 1 }
        } completion: { [weak self] in
            guard let self, slide == slides else { return }
            window.orderOut(nil)
            window.alphaValue = 1
            apply()
        }
    }

    /// The window's frame just past the edge. A window cannot be cut at a display's border, so when another display
    /// lies past the edge, the window moves only a short way and fades instead of showing on that display.
    private func hidden(_ frame: NSRect, on screen: NSScreen) -> (frame: NSRect, fade: Bool) {
        let past = frame.offsetBy(dx: settings.edge == .right ? screen.frame.maxX - frame.minX : screen.frame.minX - frame.maxX, dy: 0)
        guard NSScreen.screens.contains(where: { $0 != screen && $0.frame.intersects(past) }) else { return (past, false) }
        return (frame.offsetBy(dx: settings.edge == .right ? 60 : -60, dy: 0), true)
    }

    /// Once the pointer has been in the window, leaving it for the set time slides the window back. Until it enters
    /// (the shortcut opened the window with the pointer elsewhere) only focus loss does. A demo window stays open.
    private func watchPointer(_ window: NSWindow, entered: Bool) {
        pointerTimer?.invalidate()
        guard !Demo.isOn else { return }
        (pointerEntered, pointerLeftAt) = (entered, nil)
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer(window) }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func checkPointer(_ window: NSWindow) {
        guard window.isVisible else {
            pointerTimer?.invalidate()
            pointerTimer = nil
            return
        }
        // A menu, a sheet, a settings page or the Why This State… popover keeps the window open while it
        // shows; so does the pointer on the hover card. The card and the popover can hang past the window's edge.
        if menuOpen || window.attachedSheet != nil || (!isPreview && SettingsState.shared.holdsSessionWindow) || PanelController.shared.state.why != nil
            || HoverCard.shared.onCard || NSMouseInRect(NSEvent.mouseLocation, window.frame, false) {
            (pointerEntered, pointerLeftAt) = (true, nil)
        } else if pointerEntered {
            let left = pointerLeftAt ?? Date()
            pointerLeftAt = left
            if Date().timeIntervalSince(left) >= settings.delay { PanelController.shared.close(pointerLeft: true) }
        }
    }

    /// After the set time without focus the window slides back, unless the app takes focus again first.
    private func closeLater() {
        guard !Demo.isOn, !isPreview, let window = PanelController.shared.panel, window.isVisible else { return }
        pendingClose?.cancel()
        pendingClose = Task { @MainActor in
            try? await Task.sleep(for: .seconds(settings.delay))
            guard !Task.isCancelled, !NSApp.isActive else { return }
            PanelController.shared.close(pointerLeft: true)
        }
    }
}

/// The pill: an edge tab, square on the screen side, of clear glass with a hairline edge. While sessions run it turns
/// opaque deep blue with the running count in white (about 5:1). While Last Call has sessions it shows their count in
/// near-black: green while only results wait (Ready, Finished, Stopped), still; orange while a session needs input, or
/// red while one failed. A wait the user has not opened makes it ring: it grows (the panel frame, spec 5.7) and peeks. Each
/// tab has a glass over the count: a tumbler that pours on blue (with fizz that rises behind it), a wine glass on green,
/// a shaker on orange and a broken glass on red.
/// Both are flat colour with a hairline dark edge, so no wallpaper shows through and the tab reads on any wallpaper. Every 2 s it peeks: it eases `peek` points out from the edge
/// with a small bounce, rests, and slides back; never a colour change.
/// While Keep Awake holds the Mac, a cup is at the bottom, with the time left of a timed session under it, and
/// a pill with no count is an opaque neutral tab (spec 5.9). While the screens are dark, an eye with a slash is at the
/// top, on the same tabs (spec 5.10).
/// Right-click opens the menu. ⌘-drag moves the pill along the edge. Holding ⌘ prevents hover from opening the window.
private struct EdgePill: View {
    static let peek: CGFloat = 12, ripple: CGFloat = 30
    static let width: CGFloat = 28, height: CGFloat = 100
    /// Square on the screen side and round on the inner side, so the pill reads as part of the edge.
    static var shape: UnevenRoundedRectangle {
        let r: CGFloat = 12
        return DrawerSettings.shared.edge == .right
            ? UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r)
            : UnevenRoundedRectangle(bottomTrailingRadius: r, topTrailingRadius: r)
    }
    let model: AppModel
    let open: () -> Void
    let hover: (Bool) -> Void
    /// Called while the pill is dragged (false) and once at the end (true).
    let drag: (_ ended: Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let waiting = model.yourTurnCount, running = model.runningCount
        let ringing = model.ringing, failing = model.failedCount > 0
        let peeking = ringing && !reduceMotion
        // Red wins over orange: a failed turn stopped and does not go on by itself.
        let waitInk = failing ? NSColor(srgbRed: 0.2, green: 0.02, blue: 0.02, alpha: 1) : NSColor(srgbRed: 0.17, green: 0.1, blue: 0, alpha: 1)
        let ink: Color = model.waitCount > 0 ? Color(nsColor: waitInk) : waiting > 0 ? Color(red: 0.02, green: 0.16, blue: 0.06) : running > 0 ? .white : .primary
        let awake = KeepAwake.shared
        let mark = awake.session.hold == nil ? nil : AwakeMark(time: awake.shortTime, ink: ink)
        let dark = DarkScreens.shared.isDark ? DarkMark(ink: ink) : nil
        let marked = mark != nil || dark != nil
        Button(action: open) {
            ZStack {
                if model.waitCount > 0 {
                    let fill: NSColor = failing ? .systemRed : .systemOrange
                    if peeking {
                        RingingTab(fill: fill, ink: waitInk, count: waiting, broken: failing, right: DrawerSettings.shared.edge == .right, awake: mark, dark: dark)
                    } else {
                        tab(Color(nsColor: fill), count: waiting, ink: ink, broken: failing)
                    }
                } else if waiting > 0 {
                    tab(Color(nsColor: .systemGreen), count: waiting, ink: ink, symbol: "wineglass.fill")
                } else if running > 0 {
                    tab(.roundsBlue, count: running, ink: ink, pour: true)
                } else if marked {
                    // Opaque: on clear glass, a wallpaper of the other brightness makes a mark unreadable.
                    EdgePill.shape.fill(Color(nsColor: .windowBackgroundColor))
                }
            }
            // A ringing pill keeps its rest width; its layers peek and ring past it, into the panel's spare room.
            .frame(maxWidth: peeking ? EdgePill.width : .infinity, maxHeight: ringing ? EdgePill.height : .infinity)
            // A ringing pill draws the marks in its own layers, so they stay in the middle while the pill peeks.
            .overlay(alignment: .bottom) { if !peeking { mark.padding(.bottom, AwakeMark.bottom) } }
            .overlay(alignment: .top) { if !peeking { dark.padding(.top, DarkMark.top) } }
            .contentShape(EdgePill.shape)
            .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: ringing)
        }
        .buttonStyle(.plain)
        .glassEffect(waiting > 0 || running > 0 || marked ? .identity : .clear, in: EdgePill.shape)
        .overlay { if waiting == 0 && running == 0 { EdgePill.shape.strokeBorder(.primary.opacity(0.25), lineWidth: 1) } }
        // The pill keeps to the screen edge; the panel's spare room around it is where it peeks and the ring grows.
        // Only the pill takes the hover and the click.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: DrawerSettings.shared.edge == .right ? .trailing : .leading)
        .highPriorityGesture(DragGesture(minimumDistance: 2).modifiers(.command)
            .onChanged { _ in drag(false) }
            .onEnded { _ in drag(true) })
        .onHover { hover($0 && !NSEvent.modifierFlags.contains(.command)) }
        .contextMenu {
            KeepAwakeMenu()
            DarkScreensMenu()
            Divider()
            Button("Settings…") { SettingsState.shared.showSettings() }
            Button("Check for Updates…") { Updater.shared.check() }
            Divider()
            Button("Quit Rounds") { NSApp.terminate(nil) }
        }
        .help("Open Rounds. ⌘-drag to move.")
        .accessibilityLabel("Open Rounds")
        .accessibilityValue([waiting > 0 ? "\(waiting) in Last Call" + (failing ? ", \(model.failedCount) failed" : "") : running > 0 ? "\(running) running" : nil,
                             awake.status, dark == nil ? nil : "Screens are dark"].compactMap(\.self).joined(separator: ", "))
    }

    /// The cup, with the time left of a timed session under it.
    private struct AwakeMark: View {
        static let bottom: CGFloat = 6
        let time: String?, ink: Color

        var body: some View {
            VStack(spacing: 0) {
                Image(systemName: "cup.and.saucer.fill")
                if let time { Text(time).monospacedDigit() }
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(ink)
        }
    }

    private struct DarkMark: View {
        static let top: CGFloat = 6
        let ink: Color

        var body: some View {
            Image(systemName: "eye.slash.fill").font(.system(size: 9, weight: .medium)).foregroundStyle(ink)
        }
    }

    /// An opaque tab with the count under a symbol: a pouring tumbler with fizz behind it (`pour`), a still `symbol`, a
    /// broken glass (`broken`) or a cocktail shaker. Still: a ringing pill is a `RingingTab`, or this tab with Reduce Motion.
    private func tab(_ fill: Color, count: Int, ink: Color, pour: Bool = false, symbol: String? = nil, broken: Bool = false) -> some View {
        ZStack {
            EdgePill.shape.fill(fill)
                .overlay { if pour && !reduceMotion { Fizz() } }
                .clipShape(EdgePill.shape)
                .overlay(EdgePill.shape.strokeBorder(.black.opacity(0.3), lineWidth: 0.5))
            VStack(spacing: 7) {
                if let symbol {
                    // A served glass, still: a result waits, nothing is blocked.
                    Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                } else if broken {
                    BrokenGlass(color: ink, lineWidth: 1.5).frame(width: 11, height: 14)
                } else if pour {
                    Pour(still: reduceMotion).frame(width: 11, height: 14)
                } else {
                    Shaker().frame(width: 10, height: 16)
                }
                Text("\(count)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .tracking(-0.2)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 2)
            }
            .foregroundStyle(ink)
        }
    }

    /// A cocktail shaker (no SF Symbol has one): a cap, a strainer top and a tin that narrows to the base.
    private struct Shaker: Shape {
        func path(in r: CGRect) -> Path {
            func x(_ f: CGFloat) -> CGFloat { r.minX + f * r.width }
            func y(_ f: CGFloat) -> CGFloat { r.minY + f * r.height }
            var p = Path()
            p.addRoundedRect(in: CGRect(x: x(0.36), y: y(0), width: 0.28 * r.width, height: 0.1 * r.height), cornerSize: CGSize(width: 1, height: 1))
            p.addLines([CGPoint(x: x(0.3), y: y(0.14)), CGPoint(x: x(0.7), y: y(0.14)), CGPoint(x: x(0.86), y: y(0.4)), CGPoint(x: x(0.14), y: y(0.4))])
            p.closeSubpath()
            p.addLines([CGPoint(x: x(0.08), y: y(0.45)), CGPoint(x: x(0.92), y: y(0.45)), CGPoint(x: x(0.8), y: y(1)), CGPoint(x: x(0.2), y: y(1))])
            p.closeSubpath()
            return p
        }
    }

    /// The working rows' tumbler (`PourGlass`) in white over the blue count: it fills and empties, 2.8 s a pour. Core
    /// Animation runs it, so Rounds does no work on each frame while sessions run. Two-thirds full and still with Reduce Motion.
    private struct Pour: NSViewRepresentable {
        let still: Bool

        func makeNSView(context: Context) -> LayerView { LayerView() }
        func updateNSView(_ view: LayerView, context: Context) { view.still = still }

        /// A layer-hosting view, top-down like SwiftUI. It takes no clicks: the pill's button does.
        final class LayerView: NSView {
            var still = false { didSet { if still != oldValue { built = nil; needsLayout = true } } }
            private var built: CGSize?

            init() {
                super.init(frame: .zero)
                layer = CALayer()
                wantsLayer = true
            }
            required init?(coder: NSCoder) { fatalError() }

            override var isFlipped: Bool { true }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func layout() {
                super.layout()
                guard let root = layer, built != bounds.size else { return }
                built = bounds.size
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                let glass = PourGlass.Glass().path(in: bounds).cgPath
                // The drink fills from the base, inside the glass.
                let drink = CALayer(), clip = CALayer(), mask = CAShapeLayer(), outline = CAShapeLayer()
                drink.backgroundColor = .white
                drink.anchorPoint = CGPoint(x: 0.5, y: 1)
                drink.frame = bounds
                mask.path = glass
                clip.frame = bounds
                clip.mask = mask
                clip.addSublayer(drink)
                (outline.path, outline.fillColor, outline.strokeColor, outline.lineWidth) = (glass, nil, .white, 1.5)
                outline.lineJoin = .round
                root.sublayers = [clip, outline]
                if still {
                    drink.transform = CATransform3DMakeScale(1, 0.66, 1)
                } else {
                    let pour = CAKeyframeAnimation(keyPath: "transform.scale.y")
                    (pour.values, pour.duration, pour.repeatCount) = ((0...56).map { PourGlass.level(Double($0) / 56) }, 2.8, .infinity)
                    drink.add(pour, forKey: nil)
                }
            }
        }
    }

    /// Two bubbles that rise 70 pt from the bottom of the blue tab, behind the tumbler and the count, and fade, each in its own period; `x` is from the
    /// middle. Core Animation runs them, so Rounds does no work on each frame while sessions run.
    private struct Fizz: NSViewRepresentable {
        func makeNSView(context: Context) -> LayerView { LayerView() }
        func updateNSView(_ view: LayerView, context: Context) {}

        /// A layer-hosting view, top-down like SwiftUI. It takes no clicks: the pill's button does.
        final class LayerView: NSView {
            private var built: CGSize?

            init() {
                super.init(frame: .zero)
                layer = CALayer()
                wantsLayer = true
            }
            required init?(coder: NSCoder) { fatalError() }

            override var isFlipped: Bool { true }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func layout() {
                super.layout()
                guard let root = layer, built != bounds.size else { return }
                built = bounds.size
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                root.sublayers = nil
                for (x, size, period) in [(-4.0, 4.0, 1.9), (3, 3, 2.6)] {
                    let bubble = CALayer()
                    bubble.bounds.size = CGSize(width: size, height: size)
                    bubble.cornerRadius = size / 2
                    bubble.backgroundColor = .white
                    bubble.opacity = 0
                    let bottom = bounds.maxY - 8 - size / 2
                    bubble.position = CGPoint(x: bounds.midX + x, y: bottom)
                    let rise = CABasicAnimation(keyPath: "position.y")
                    (rise.fromValue, rise.toValue) = (bottom, bottom - 70)
                    let fade = CAKeyframeAnimation(keyPath: "opacity")
                    (fade.values, fade.keyTimes) = ([0, 1, 0], [0, 0.15, 1])
                    for animation in [rise, fade] as [CAAnimation] {
                        (animation.duration, animation.repeatCount) = (period, .infinity)
                        bubble.add(animation, forKey: nil)
                    }
                    root.addSublayer(bubble)
                }
            }
        }
    }

    /// The ringing pill (an unseen wait, without Reduce Motion), as layers that Core Animation runs. Every 2 s the pill
    /// peeks `peek` points out from the edge with a small bounce, rests and slides back; a ring in its colour grows out of
    /// it and fades; the shaker shakes, or the glass becomes whole, shakes and breaks. The render server runs the cycle,
    /// so Rounds does no work on each frame (the same keyframes in SwiftUI took about 15% CPU). The layers draw past the
    /// view, into the panel's spare room.
    private struct RingingTab: NSViewRepresentable {
        let fill: NSColor, ink: NSColor, count: Int, broken: Bool, right: Bool, awake: AwakeMark?, dark: DarkMark?

        func makeNSView(context: Context) -> LayerView { LayerView() }
        func updateNSView(_ view: LayerView, context: Context) { view.show(self) }

        /// One cycle: how far the pill peeks (`extra`), the ring (0 to 1), the shake angle and how far the glass is
        /// broken (`BrokenGlass.broken`). At rest the glass is broken (the start and the end).
        private struct Cycle { var extra = 0.0, ring = 0.0, angle = 0.0, broken = 1.0 }
        private static let cycle = KeyframeTimeline(initialValue: Cycle()) {
            KeyframeTrack(\.extra) {
                SpringKeyframe(EdgePill.peek, duration: 0.35, spring: .bouncy)
                LinearKeyframe(EdgePill.peek, duration: 0.3)
                SpringKeyframe(0, duration: 0.45, spring: .smooth)
            }
            KeyframeTrack(\.ring) {
                MoveKeyframe(0)
                CubicKeyframe(1, duration: 1.2)
            }
            KeyframeTrack(\.angle) {
                for angle in [-16.0, 16, -16, 16, -16, 16] { LinearKeyframe(angle, duration: 0.09) }
                SpringKeyframe(0, duration: 0.2)
            }
            KeyframeTrack(\.broken) {
                MoveKeyframe(0)
                LinearKeyframe(0, duration: 0.6)
                LinearKeyframe(1, duration: 0.4)
            }
        }
        /// The cycle at 60 points a second; Core Animation runs straight lines between them.
        private static let samples = (0...120).map { cycle.value(time: Double($0) / 60) }

        /// A layer-hosting view, top-down like SwiftUI. It takes no clicks: the pill's button does.
        final class LayerView: NSView {
            private var tab: RingingTab?
            private var built: (RingingTab, CGSize)?
            private let awakeLayer = CALayer(), darkLayer = CALayer()

            init() {
                super.init(frame: .zero)
                layer = CALayer()
                wantsLayer = true
            }
            required init?(coder: NSCoder) { fatalError() }

            override var isFlipped: Bool { true }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func show(_ tab: RingingTab) {
                self.tab = tab
                needsLayout = true
            }

            override func layout() {
                super.layout()
                guard let tab else { return }
                // Before the check below: a new minute does not start the cycle again.
                draw(tab.awake, in: awakeLayer) { self.bounds.height - AwakeMark.bottom - $0 }
                draw(tab.dark, in: darkLayer) { _ in DarkMark.top }
                guard built.map({ $0.0.fill != tab.fill || $0.0.count != tab.count || $0.0.broken != tab.broken
                    || $0.0.right != tab.right || $0.1 != bounds.size }) ?? true else { return }
                built = (tab, bounds.size)
                build(tab)
            }

            /// `top`: from the height of the mark to its place.
            private func draw(_ view: (some View)?, in mark: CALayer, top: (CGFloat) -> CGFloat) {
                let scale = window?.backingScaleFactor ?? 2
                let renderer = view.map(ImageRenderer.init)
                renderer?.scale = scale
                let image = renderer?.cgImage
                let size = CGSize(width: CGFloat(image?.width ?? 0) / scale, height: CGFloat(image?.height ?? 0) / scale)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                (mark.contents, mark.contentsScale) = (image, scale)
                mark.frame = CGRect(origin: CGPoint(x: ((bounds.width - size.width) / 2 * scale).rounded() / scale, y: top(size.height)), size: size)
                CATransaction.commit()
            }

            override func viewDidChangeEffectiveAppearance() { built = nil; needsLayout = true }
            override func viewDidChangeBackingProperties() { built = nil; needsLayout = true }

            /// Makes the layers at rest and starts the cycle 0.1 s from now.
            private func build(_ tab: RingingTab) {
                guard let root = layer else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                root.sublayers = nil
                let size = bounds.size, scale = window?.backingScaleFactor ?? 2
                var fill = CGColor.clear, ink = CGColor.clear
                effectiveAppearance.performAsCurrentDrawingAppearance { fill = tab.fill.cgColor; ink = tab.ink.cgColor }
                // The pill with `extra` points of peek on the inner side.
                func pill(_ extra: Double, inset: CGFloat) -> CGPath {
                    let rect = CGRect(x: tab.right ? -extra : 0, y: 0, width: size.width + extra, height: size.height)
                    return EdgePill.shape.inset(by: inset).path(in: rect).cgPath
                }
                func shape(_ path: CGPath, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 0) -> CAShapeLayer {
                    let layer = CAShapeLayer()
                    layer.frame = CGRect(origin: .zero, size: size)
                    (layer.path, layer.fillColor, layer.strokeColor, layer.lineWidth) = (path, fill, stroke, width)
                    layer.lineCap = .round
                    layer.lineJoin = .round
                    return layer
                }
                var cycle: [(CALayer, String, [Any])] = []

                let body = shape(pill(0, inset: 0), fill: fill)
                let edge = shape(pill(0, inset: 0.25), stroke: NSColor.black.withAlphaComponent(0.3).cgColor, width: 0.5)
                cycle += [(body, "path", RingingTab.samples.map { pill($0.extra, inset: 0) }),
                          (edge, "path", RingingTab.samples.map { pill($0.extra, inset: 0.25) })]

                // The count under the shaker or the glass, and the awake and dark marks, in the middle of the visible pill.
                let content = CALayer()
                content.frame = body.frame
                cycle.append((content, "transform.translation.x", RingingTab.samples.map { (tab.right ? -0.5 : 0.5) * $0.extra }))
                var font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
                func text() -> NSAttributedString {
                    NSAttributedString(string: "\(tab.count)", attributes: [.font: font, .foregroundColor: ink, .kern: -0.2])
                }
                if text().size().width > size.width - 4 {
                    font = .monospacedDigitSystemFont(ofSize: max(7, 14 * (size.width - 4) / text().size().width), weight: .semibold)
                }
                let count = CATextLayer()
                count.string = text()
                count.alignmentMode = .center
                count.contentsScale = scale
                let textHeight = ceil(text().size().height)
                let iconSize = tab.broken ? CGSize(width: 11, height: 14) : CGSize(width: 10, height: 16)
                let top = (size.height - iconSize.height - 7 - textHeight) / 2
                count.frame = CGRect(x: 0, y: top + iconSize.height + 7, width: size.width, height: textHeight)
                let icon = CALayer()
                icon.frame = CGRect(origin: CGPoint(x: (size.width - iconSize.width) / 2, y: top), size: iconSize)
                let unit = CGRect(origin: .zero, size: iconSize)
                cycle.append((icon, "transform.rotation.z", RingingTab.samples.map { $0.angle * .pi / 180 }))
                if tab.broken {
                    // Shakes from its base.
                    icon.anchorPoint = CGPoint(x: 0.5, y: 1)
                    icon.position = CGPoint(x: icon.position.x, y: icon.frame.maxY + iconSize.height / 2)
                    func lines(_ points: [CGPoint]) -> CGPath {
                        Path { $0.addLines(points.map { CGPoint(x: $0.x * iconSize.width, y: $0.y * iconSize.height) }) }.cgPath
                    }
                    func glass(_ points: [CGPoint]) -> CAShapeLayer {
                        let layer = shape(lines(points), stroke: ink, width: 1.5)
                        layer.frame = unit
                        return layer
                    }
                    let crack = RingingTab.samples.map { min($0.broken * 2, 1) }, fall = RingingTab.samples.map { max($0.broken * 2 - 1, 0) }
                    let outline = glass(BrokenGlass.outline), split = glass(BrokenGlass.split), line = glass(BrokenGlass.crack)
                    // The shard tips off; whole, its own break line is hidden, so the rim reads as one line.
                    let shard = CALayer(), rim = glass(Array(BrokenGlass.shard.prefix(3))), cut = glass(Array(BrokenGlass.shard.suffix(3)))
                    shard.frame = unit
                    shard.addSublayer(rim)
                    shard.addSublayer(cut)
                    let pivot = CGPoint(x: 0.96 * iconSize.width, y: 0.35 * iconSize.height)
                    func tip(_ fall: Double) -> CATransform3D {
                        // About the pivot, as SwiftUI's rotation then offset.
                        var t = CATransform3DMakeTranslation(pivot.x - unit.midX, pivot.y - unit.midY, 0)
                        t = CATransform3DRotate(t, 15 * fall * .pi / 180, 0, 0, 1)
                        t = CATransform3DTranslate(t, unit.midX - pivot.x, unit.midY - pivot.y, 0)
                        return CATransform3DConcat(t, CATransform3DMakeTranslation(0.5 * fall, 2.5 * fall, 0))
                    }
                    shard.transform = tip(1)
                    cycle += [(line, "strokeEnd", crack), (split, "strokeEnd", crack),
                              (shard, "transform", fall.map { NSValue(caTransform3D: tip($0)) }),
                              (cut, "opacity", fall.map { $0 > 0 ? 1 : 0 })]
                    [outline, line, split, shard].forEach(icon.addSublayer)
                } else {
                    icon.addSublayer(shape(Shaker().path(in: unit).cgPath, fill: ink))
                }
                content.addSublayer(icon)
                content.addSublayer(count)
                content.addSublayer(awakeLayer)
                content.addSublayer(darkLayer)

                // Grows from the screen edge, inwards and up and down.
                let ring = shape(pill(0, inset: 1.5), stroke: fill, width: 3)
                ring.anchorPoint = CGPoint(x: tab.right ? 1 : 0, y: 0.5)
                ring.position = CGPoint(x: tab.right ? size.width : 0, y: size.height / 2)
                ring.opacity = 0
                cycle += [(ring, "path", RingingTab.samples.map { pill($0.extra, inset: 1.5) }),
                          (ring, "transform.scale", RingingTab.samples.map { 1 + 0.7 * $0.ring }),
                          (ring, "opacity", RingingTab.samples.map { $0.ring == 0 ? 0 : 1 - $0.ring })]

                [body, edge, content, ring].forEach(root.addSublayer)
                let start = CACurrentMediaTime() + 0.1
                for (layer, key, values) in cycle {
                    let animation = CAKeyframeAnimation(keyPath: key)
                    (animation.values, animation.duration, animation.beginTime, animation.repeatCount) = (values, 2, start, .infinity)
                    layer.add(animation, forKey: key)
                }
            }
        }
    }
}
