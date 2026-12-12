import AppKit

/// Rounds is a background app with no Dock icon. While one of its windows is open (Settings, the Pull Requests window), it
/// is a regular app: a Dock icon, Command-Tab and the app menus (spec 5.4). One owner counts the open windows, so the
/// close of one window does not hide the Dock icon of another.
@MainActor public enum AppWindows {
    private static var open: Set<String> = []

    public static func opened(_ window: String) {
        open.insert(window)
        NSApp.setActivationPolicy(.regular)
    }

    public static func closed(_ window: String) {
        open.remove(window)
        if open.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}
