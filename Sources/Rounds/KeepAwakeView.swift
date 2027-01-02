import RoundsUI
import SwiftUI
import UniformTypeIdentifiers

/// The sections of the Keep Awake page of Settings (spec 5.9).
struct KeepAwakeSettings: View {
    @Bindable var awake = KeepAwake.shared
    var dark = DarkScreens.shared
    let state: SettingsState

    var body: some View {
        Section {
            switch awake.holder(dark) {
            case .session(let status):
                CardHeading(status, line: awakeLine, mark: FilledMark(symbol: "cup.and.saucer.fill", base: .systemGreen, size: FilledMark.large)) {
                    Button("Stop", action: awake.stop).accessibilityLabel("Stop Keeping Awake")
                }
            case .darkScreens:
                CardHeading("Awake while the screens are dark", line: "Dark Screens does not let the Mac sleep.",
                               mark: FilledMark(symbol: "cup.and.saucer.fill", base: .systemGreen, size: FilledMark.large)) { KeepAwakeTimes(awake: awake).menuName("Keep Mac Awake") }
            case nil:
                CardHeading("The Mac can sleep", line: awake.running.isEmpty ? "Nothing keeps it awake now." : "You stopped it, so the running apps do not keep it awake.",
                               mark: FilledMark(symbol: "cup.and.saucer", base: nil, size: FilledMark.large)) { KeepAwakeTimes(awake: awake).menuName("Keep Mac Awake") }
            }
        }
        Section {
            CardHeading("While an app runs", line: "Any of these apps keeps the Mac awake.") { Button("Add App…", action: addApps) }
            ForEach(awake.apps, id: \.self, content: app)
            if let error = awake.addError {
                NoteLine(error, .failed)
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
                    Text("\(awake.moveMinutes) min").monospacedDigit().fixedSize()
                }
            } label: {
                described("Move the mouse every", "Only after no input for this time.")
            }
            if !awake.canMove {
                LabeledContent {
                    Button("Allow…", action: awake.askForAccess)
                } label: {
                    NoteLine("The mouse move is off: macOS needs the Accessibility permission for Rounds.", .needsUser)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: PageLayout.help) {
                NoteLine("A closed lid still puts the Mac to sleep.")
                NoteLine("Right-click the pill to start or stop from any app.")
            }
        }
        // The user can change the permission in System Settings and come back.
        .onAppear {
            awake.addError = nil
            awake.tick()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in awake.tick() }
    }

    /// An app that runs, or dark screens, can keep the Mac awake after the end of a timed session.
    private var awakeLine: String {
        if case .until = awake.session.hold, awake.running.isEmpty, !dark.isDark { return "Then the Mac and its displays can sleep again." }
        return "The Mac and its displays do not sleep."
    }

    private func app(_ id: String) -> some View {
        let name = KeepAwake.name(of: id), button = "remove-\(id)", runs = awake.running.contains(id)
        return HStack(spacing: Space.sm) {
            Image(nsImage: KeepAwake.url(of: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .applicationBundle))
                .resizable().frame(width: 20, height: 20).frame(width: FilledMark.large)
                .accessibilityHidden(true)
            Text(name)
            Spacer(minLength: 0)
            DotText(runs ? "Running" : "Not running", runs ? .green : .gray).foregroundStyle(runs ? .primary : .secondary).fixedSize()
            Button { awake.apps.removeAll { $0 == id } } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12, height: 12).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .padding(4)
            .hoverFill(state.hoveredButton == button)
            .onHover { if $0 { state.hoveredButton = button } else if state.hoveredButton == button { state.hoveredButton = nil } }
            .help("Remove")
            .accessibilityLabel("Remove \(name)")
            // The cross ends on the edge of the controls.
            .padding(.trailing, -4)
        }
        .accessibilityElement(children: .contain)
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
    private let awake = KeepAwake.shared

    var body: some View {
        if let status = awake.status {
            Section(status) { Button("Stop Keeping Awake", action: awake.stop) }
        }
        KeepAwakeTimes(awake: awake)
    }
}

/// The menu that starts a session, in the pill's menu and on the page.
struct KeepAwakeTimes: View {
    private static let times = [("For 15 Minutes", 15), ("For 30 Minutes", 30), ("For 1 Hour", 60), ("For 2 Hours", 120), ("For 5 Hours", 300)]
    let awake: KeepAwake

    var body: some View {
        Menu("Keep Mac Awake") {
            Button("Indefinitely") { awake.start(minutes: nil) }
            ForEach(Self.times, id: \.1) { title, minutes in Button(title) { awake.start(minutes: minutes) } }
            Button("Other…", action: TimeAlert.show)
        }
    }
}

/// Asks for the minutes of a session (Other…).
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
