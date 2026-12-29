import AutoGit
import SwiftUI

// No @State here: Command Line Tools ship no SwiftUIMacros plugin, so view state lives in @Observable objects.
final class RoundsDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // The first moment at which the app can make a window.
    @MainActor func applicationWillFinishLaunching(_ notification: Notification) { DarkScreens.shared.start() }

    // SwiftUI opens no window here, because the scene opens none at launch. The pill counts as a visible window, so `flag` says nothing.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsState.shared.show()
        return false
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) { AutoGitFeature.willTerminate() }
}

@main
struct RoundsApp: App {
    @NSApplicationDelegateAdaptor(RoundsDelegate.self) private var delegate
    private let model = AppModel.shared

    init() {
        AutoGitFeature.runCommandLine()
        AutoGitAttention.changed = { AppModel.shared.pullRequestsChanged() }
        AutoGitFeature.showPage = { if let page = SettingsPage(rawValue: $0) { SettingsState.shared.show(page) } }
        // Hover hints (`.help`) show after 0.5 s: the system default (key not set) felt slower than 1 s.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        HotkeyManager.shared.onPress = { PanelController.shared.toggle() }
        HotkeyManager.shared.isOn = true
        // NSApp does not exist yet in App.init; the drawer makes its pill once the app runs. The pill is the app's only
        // visible entry point: there is no menu bar item (spec 5.1).
        DispatchQueue.main.async {
            EdgeDrawer.shared.start()
            PanelController.shared.prepare()
            Demo.start()
            KeepAwake.shared.start()
            Updater.shared.start()
            AutoGitFeature.start()
        }
    }

    var body: some Scene {
        Window("Rounds", id: SettingsState.windowID) {
            SettingsView(model: model, state: SettingsState.shared)
        }
        .defaultSize(width: 960, height: 844)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsState.shared.showSettings() }.keyboardShortcut(",")
            }
            // SwiftUI lists the window in the Window menu only when the app has more than one `Window` scene.
            CommandGroup(after: .singleWindowList) {
                Button("Rounds") { SettingsState.shared.show() }
            }
            AutoGitCommands()
        }
    }
}
