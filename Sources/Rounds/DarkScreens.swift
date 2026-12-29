import AppKit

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

    /// The displays that a window of these covers, as the window server shows it.
    func covered(_ displays: [CGDirectDisplayID: CGRect]) -> Set<CGDirectDisplayID> {
        Set(displays.filter { id, bounds in
            guard let window = windows[id], window.windowNumber > 0,
                  let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]])?.first,
                  info[kCGWindowIsOnscreen as String] as? Bool == true, let shown = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: shown) else { return false }
            return frame.contains(bounds)
        }.keys)
    }

    /// Does not show it.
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
        /// AppKit would keep it below the menu bar.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}
