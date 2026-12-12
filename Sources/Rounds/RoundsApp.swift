import AutoGit
import SwiftUI

// No @State here: Command Line Tools ship no SwiftUIMacros plugin, so view state lives in @Observable objects.
final class RoundsDelegate: NSObject, NSApplicationDelegate {
    // Rounds stays open when its last window (Settings or the Pull Requests window) closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @MainActor func applicationWillTerminate(_ notification: Notification) { AutoGitFeature.willTerminate() }
}

@main
struct RoundsApp: App {
    @NSApplicationDelegateAdaptor(RoundsDelegate.self) private var delegate
    private let model = AppModel.shared

    init() {
        AutoGitFeature.runCommandLine()
        AutoGitAttention.changed = { AppModel.shared.pullRequestsChanged() }
        AutoGitFeature.selectSettingsPage = { SettingsState.shared.page = SettingsPage(rawValue: $0.rawValue) }
        // Hover hints (`.help`) show after 0.5 s: the system default (key not set) felt slower than 1 s.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        HotkeyManager.shared.onPress = { PanelController.shared.toggle() }
        HotkeyManager.shared.register(HotkeyManager.saved())
        // NSApp does not exist yet in App.init; the drawer makes its pill once the app runs. The pill is the app's only
        // visible entry point: there is no menu bar item (spec 5.1).
        DispatchQueue.main.async {
            EdgeDrawer.shared.start()
            PanelController.shared.prepare()
            Demo.start()
            Updater.shared.start()
            AutoGitFeature.start()
        }
    }

    var body: some Scene {
        Settings {
            SettingsView(model: model, state: SettingsState.shared)
        }
        .windowResizability(.contentMinSize)
        AutoGitScenes()
    }
}
