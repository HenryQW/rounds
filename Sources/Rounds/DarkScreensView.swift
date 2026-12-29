import RoundsUI
import SwiftUI

/// The sections of the Dark Screens page of Settings (spec 5.10).
struct DarkScreensSettings: View {
    @Bindable private var dark = DarkScreens.shared
    private let hotkey = HotkeyManager.darkScreens
    let recorder: RecorderState

    var body: some View {
        Section {
            Toggle(isOn: $dark.followsSharing) {
                described("Darken during Screen Sharing", "Starts when another Mac connects. The screens stay dark after it disconnects.", column: false)
            }
        }
        Section {
            LabeledContent {
                ShortcutRecorder(shortcut: hotkey.current, state: recorder) { hotkey.register($0) }
            } label: {
                described("Dark screens shortcut", "Darkens or lights up the screens, but not while Screen Sharing is in front on this Mac.", column: false)
            }
            .help("Works while the switch is on or the screens are dark. If Screen Sharing is in front on this Mac, bring another app to the front first.")
            if hotkey.current == nil {
                Text("With no shortcut, only the pill lights up the screens, and you cannot see the pill on this Mac.").foregroundStyle(.orange)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let message = recorder.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                Text("Screenshots and the remote view stay normal. The Mac stays unlocked: its keyboard and mouse still work.").foregroundStyle(.secondary)
            }
        }
    }
}

/// The part of the pill's right-click menu that makes the screens dark or lights them up.
struct DarkScreensMenu: View {
    private let dark = DarkScreens.shared

    var body: some View {
        if dark.isDark {
            Section("Screens are dark") { Button("Light Up Screens", action: dark.toggle) }
        } else {
            Button("Darken Screens", action: dark.toggle)
        }
    }
}
