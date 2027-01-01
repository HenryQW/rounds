import RoundsUI
import SwiftUI

/// The sections of the Dark Screens page of Settings (spec 5.10).
struct DarkScreensSettings: View {
    @Bindable var dark = DarkScreens.shared
    var hotkey = HotkeyManager.darkScreens
    let recorder: RecorderState

    var body: some View {
        Section {
            if dark.isDark {
                CardHeading("Screens are dark", line: "The Mac stays unlocked: its keyboard and mouse still work.",
                               mark: FilledMark(symbol: "eye.slash.fill", base: .systemGreen, size: FilledMark.large)) { DarkScreensButton(dark: dark) }
            } else {
                CardHeading("Screens are normal", line: "When they are dark, the Mac stays unlocked: its keyboard and mouse still work.",
                               mark: FilledMark(symbol: "display", base: nil, size: FilledMark.large)) { DarkScreensButton(dark: dark) }
            }
        }
        Section {
            Toggle(isOn: $dark.followsSharing) {
                described("Darken during Screen Sharing", "Starts when another Mac connects. The screens stay dark after it disconnects.", column: false)
            }
            LabeledContent {
                ShortcutRecorder(shortcut: hotkey.current, state: recorder) { hotkey.register($0) }
            } label: {
                described("Dark screens shortcut", "Darkens or lights up the screens, but not while Screen Sharing is in front on this Mac.", column: false)
            }
            .help("Works while the switch is on or the screens are dark. If Screen Sharing is in front on this Mac, bring another app to the front first.")
            if hotkey.current == nil {
                NoteLine("With no shortcut, only the pill and this page light up the screens, and you cannot see them on this Mac.", needsUser: true)
            }
        } footer: {
            VStack(alignment: .leading, spacing: Space.xxs) {
                if let message = recorder.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                NoteLine("Screenshots and the remote view stay normal.")
            }
        }
    }
}

/// The part of the pill's right-click menu that makes the screens dark or lights them up.
struct DarkScreensMenu: View {
    private let dark = DarkScreens.shared

    var body: some View {
        if dark.isDark {
            Section("Screens are dark") { DarkScreensButton(dark: dark) }
        } else {
            DarkScreensButton(dark: dark)
        }
    }
}

/// The same action in the pill's menu and on the page.
struct DarkScreensButton: View {
    let dark: DarkScreens

    var body: some View { Button(dark.isDark ? "Light Up Screens" : "Darken Screens", action: dark.toggle) }
}
