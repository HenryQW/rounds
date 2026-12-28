import RoundsUI
import SwiftUI
import UniformTypeIdentifiers

/// The sections of the Keep Awake page of Settings (spec 5.9).
struct KeepAwakeSettings: View {
    @Bindable private var awake = KeepAwake.shared
    let state: SettingsState

    var body: some View {
        Section {
            ForEach(awake.apps, id: \.self, content: app)
            LabeledContent {
                Button("Add App…", action: addApps)
            } label: {
                described("While an app runs", "The Mac stays awake while one of these apps runs.", column: false)
            }
        } footer: {
            if let error = awake.addError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { Double(awake.moveMinutes) }, set: { awake.moveMinutes = Int($0.rounded()) }),
                           in: Double(KeepAwake.moveRange.lowerBound)...Double(KeepAwake.moveRange.upperBound), step: 1)
                        .labelsHidden()
                        .frame(width: 160)
                        .accessibilityLabel("Move the mouse every")
                        .accessibilityValue("\(awake.moveMinutes) min")
                    Text("\(awake.moveMinutes) min").monospacedDigit()
                }
            } label: {
                described("Move the mouse every", "Only after no input for this time.")
            }
            if !awake.canMove {
                LabeledContent {
                    Button("Allow…", action: awake.askForAccess)
                } label: {
                    Text("The mouse move is off: macOS needs the Accessibility permission for Rounds.").foregroundStyle(.orange)
                }
            }
        } footer: {
            Text("Right-click the pill to start or stop. A closed lid still puts the Mac to sleep.").foregroundStyle(.secondary)
        }
        // The user can change the permission in System Settings and come back.
        .onAppear {
            awake.addError = nil
            awake.tick()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in awake.tick() }
    }

    private func app(_ id: String) -> some View {
        let name = KeepAwake.name(of: id), button = "remove-\(id)"
        return LabeledContent {
            Button { awake.apps.removeAll { $0 == id } } label: { Image(systemName: "minus").frame(width: 12, height: 12).contentShape(.rect) }
                .buttonStyle(.borderless)
                .padding(4)
                .hoverFill(state.hoveredButton == button)
                .onHover { if $0 { state.hoveredButton = button } else if state.hoveredButton == button { state.hoveredButton = nil } }
                .help("Remove")
                .accessibilityLabel("Remove \(name)")
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: KeepAwake.url(of: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .applicationBundle))
                    .resizable().frame(width: 20, height: 20)
                Text(name)
            }
        }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK { awake.add(panel.urls) }
    }
}

/// The part of the pill's right-click menu that starts and stops a session.
struct KeepAwakeMenu: View {
    private static let times = [("For 15 Minutes", 15), ("For 30 Minutes", 30), ("For 1 Hour", 60), ("For 2 Hours", 120), ("For 5 Hours", 300)]
    private let awake = KeepAwake.shared

    var body: some View {
        if let status = awake.status {
            Section(status) { Button("Stop Keeping Awake", action: awake.stop) }
        }
        Menu("Keep Mac Awake") {
            Button("Indefinitely") { awake.start(minutes: nil) }
            ForEach(Self.times, id: \.1) { title, minutes in Button(title) { awake.start(minutes: minutes) } }
            Button("Other…", action: TimeAlert.show)
        }
    }
}

/// Asks for the minutes of a session (Other…). Start is off while the field has no whole number in the range.
@MainActor private final class TimeAlert: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert(), field = NSTextField(string: "60")

    static func show() {
        // The run loop starts it: a modal session inside a job of the main queue holds all later jobs.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                // The field holds its delegate weakly.
                let alert = TimeAlert()
                withExtendedLifetime(alert) { alert.run() }
            }
        }
    }

    private func run() {
        let range = KeepAwake.timeRange
        alert.messageText = "Keep Mac Awake"
        alert.informativeText = "Type the time in minutes, from \(range.lowerBound) to \(range.upperBound)."
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        field.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
        field.alignment = .right
        field.setAccessibilityLabel("Minutes")
        field.delegate = self
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, let minutes = KeepAwake.minutes(from: field.stringValue) else { return }
        KeepAwake.shared.start(minutes: minutes)
    }

    func controlTextDidChange(_ notification: Notification) {
        alert.buttons[0].isEnabled = KeepAwake.minutes(from: field.stringValue) != nil
    }
}
