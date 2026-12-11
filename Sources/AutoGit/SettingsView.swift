import AppKit
import Observation
import AutoGitCore
import SwiftUI

/// A setting that the user types. It saves when the user presses Return or the field loses focus, not on each key.
enum TextSetting: Hashable {
    case interval, reviewBody, requireLabel, workspace
}

@MainActor @Observable
final class SettingsModel {
    /// The settings as saved: each change saves at once (SET-5). Demo mode starts from its placeholder settings.
    private(set) var fields = Demo.isOn ? Demo.config : ConfigFields()
    private var doc: ConfigDocument?
    /// The bytes of config.json at the last load or save, to see a change made on disk since then.
    @ObservationIgnored private var written: Data?
    var loadError: String?
    /// The text of a field that the user edits and that is not saved yet; nil shows the saved value.
    var drafts: [TextSetting: String] = [:]
    /// Why the draft of a field was not saved. The field keeps its text.
    var fieldErrors: [TextSetting: String] = [:]
    /// The window's undo manager: Undo and Redo step through the saved changes. The view sets it.
    @ObservationIgnored weak var undoManager: UndoManager?
    let authors = ListEditorModel()
    let owners = ListEditorModel()
    let bases = ListEditorModel()
    let keywords = ListEditorModel()
    let paths = ListEditorModel()
    let teams = ListEditorModel()
    let mergeBases = ListEditorModel()
    /// Open at login, from the system's login item record for this app.
    /// The open PR count next to the menu bar icon (MNU-2). Applies at once and is kept across launches; demo mode shows
    /// it and saves nothing.
    var showPRCount = Demo.isOn || UserDefaults.standard.bool(forKey: SettingsModel.prCountKey) {
        didSet { if !Demo.isOn { UserDefaults.standard.set(showPRCount, forKey: Self.prCountKey) } }
    }
    private static let prCountKey = "showPRCount"
    /// The open PRs as items in the menu bar menu (MNU-3). Applies at once and is kept across launches; demo mode shows
    /// them and saves nothing.
    var showPRsInMenu = Demo.isOn || UserDefaults.standard.bool(forKey: SettingsModel.prsInMenuKey) {
        didSet { if !Demo.isOn { UserDefaults.standard.set(showPRsInMenu, forKey: Self.prsInMenuKey) } }
    }
    private static let prsInMenuKey = "showPRsInMenu"
    /// One notice when a fetch or a pass changes something (NTF-1). On by default, applies at once and is kept across
    /// launches; demo mode shows it on and saves nothing.
    var notify = Demo.isOn || Notifier.isOn {
        didSet { if !Demo.isOn { UserDefaults.standard.set(notify, forKey: Notifier.key) } }
    }

    /// Reads config.json again, so a change on disk shows when the window opens. A change on disk clears Undo: an undo
    /// would write over it. Demo mode reads no file.
    func load() {
        guard !Demo.isOn else { return }
        do {
            let d = try ConfigDocument.load(from: Paths.config)
            doc = d
            written = try? Data(contentsOf: Paths.config)
            if d.fields != fields {
                undoManager?.removeAllActions(withTarget: self)
                fields = d.fields
            }
            loadError = nil
        } catch {
            doc = nil
            loadError = "Cannot read \(Paths.config.path): \(error.localizedDescription)"
        }
    }

    /// A binding that saves each change at once.
    func binding<T>(_ path: WritableKeyPath<ConfigFields, T>) -> Binding<T> {
        Binding(get: { self.fields[keyPath: path] }, set: { self.change(path, $0) })
    }

    /// Saves one value at once. A change that cannot be saved shows an alert and is not kept.
    func change<T>(_ path: WritableKeyPath<ConfigFields, T>, _ value: T) {
        do {
            try save(path, value)
        } catch {
            showAlert("Could Not Save Settings", error.localizedDescription)
        }
    }

    func save<T>(_ path: WritableKeyPath<ConfigFields, T>, _ value: T) throws {
        // A change made on disk since the last load or save stays: the new value goes on top of it.
        _ = diskChanged()
        var f = fields
        f[keyPath: path] = value
        try save(f)
    }

    /// Validates `new`, writes it to config.json (atomic, sectioned, unknown keys kept; demo mode writes no file) and
    /// registers its undo. A value that is not valid throws and changes nothing.
    func save(_ new: ConfigFields) throws {
        let valid = try Validation.validate(new)
        guard valid != fields else { return }
        if !Demo.isOn {
            guard let doc else { return }
            let data = try doc.encoded(with: valid)
            // The first save of a new install makes the folder.
            try FileManager.default.createDirectory(at: Paths.config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: Paths.config, options: .atomic)
            self.doc = try ConfigDocument(data: data)
            written = data
        }
        let old = fields
        fields = valid
        // An undo saves the fields before the change; the undo of that undo is the redo.
        undoManager?.registerUndo(withTarget: self) { $0.restore(old) }
    }

    /// True when config.json changed on disk since the last load or save. The fields then take the file, and Undo
    /// clears: its snapshots are older than the file and would write over the change (SET-5).
    private func diskChanged() -> Bool {
        guard !Demo.isOn, (try? Data(contentsOf: Paths.config)) != written else { return false }
        load()
        undoManager?.removeAllActions(withTarget: self)
        return true
    }

    /// Undo and Redo: saves `old` again and drops the drafts, so each field shows the value that it saves. After a
    /// change on disk it writes nothing.
    private func restore(_ old: ConfigFields) {
        drafts = [:]
        fieldErrors = [:]
        guard !diskChanged() else { return }
        do {
            try save(old)
        } catch {
            showAlert("Could Not Save Settings", error.localizedDescription)
        }
    }

    /// The text that a field shows: its draft while the user edits it, else the saved value.
    func text(_ s: TextSetting) -> Binding<String> {
        Binding(get: {
            if let draft = self.drafts[s] { return draft }
            return switch s {
            case .interval: String(self.fields.intervalMinutes)
            case .reviewBody: self.fields.approve.reviewBody
            case .requireLabel: self.fields.merge.requireLabel
            case .workspace: self.fields.linearWorkspace
            }
        }, set: { self.drafts[s] = $0 })
    }

    /// Saves the draft of a field (Return or focus loss). A value that is not valid stays in the field with its error.
    func commit(_ s: TextSetting) {
        guard let text = drafts[s] else { return }
        do {
            switch s {
            case .interval: try save(\.intervalMinutes, Validation.interval(text))
            case .reviewBody: try save(\.approve.reviewBody, text)
            case .requireLabel: try save(\.merge.requireLabel, text)
            case .workspace: try save(\.linearWorkspace, text)
            }
            discardDraft(s)
        } catch {
            fieldErrors[s] = error.localizedDescription
        }
    }

    func discardDraft(_ s: TextSetting) {
        drafts[s] = nil
        fieldErrors[s] = nil
    }

    /// Saves every draft, for a page that closes while a field has focus.
    func commitDrafts() {
        for s in drafts.keys { commit(s) }
    }
}

@MainActor @Observable
final class ListEditorModel {
    var input = ""
    var selection = Set<String>()
    var error: String?
}

struct SettingsView: View {
    /// Names every base branch, so the note never claims a branch that is not in the list.
    static func mergeBasesNote(_ bases: [String]) -> String {
        guard !bases.isEmpty else { return "Auto-merge merges nothing until you add a base branch." }
        let list = ListFormatter.localizedString(byJoining: bases)
        return "Auto-merge merges PRs into \(list) without you."
    }

    @Bindable var model: SettingsModel
    /// One of `Page.settings`.
    let page: Page
    @Environment(\.undoManager) private var undoManager
    /// The text field that has focus; when it loses focus, its draft saves.
    @FocusState private var focus: TextSetting?

    init(model: SettingsModel, page: Page) {
        _model = Bindable(model)
        self.page = page
    }

    /// One Settings page of the Auto Git window (D15). Each change saves at once (SET-5).
    var body: some View {
        VStack(spacing: 0) {
            if let error = model.loadError {
                ContentUnavailableView("Cannot Read Settings", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxHeight: .infinity)
            } else {
                form.id(page)
            }
        }
        .navigationTitle("Settings")
        // The file that each change writes. Demo mode writes no file, so it shows no path (WIN-4).
        .navigationSubtitle(Demo.isOn ? "" : "~/.config/auto-git/config.json")
        .onAppear {
            model.undoManager = undoManager
            model.load()
        }
        .onChange(of: focus) { old, _ in if let old { model.commit(old) } }
        .onDisappear {
            model.commitDrafts()
            // Undo belongs to this page: on another page, Command-Z would change a setting that the user cannot see.
            undoManager?.removeAllActions(withTarget: model)
        }
    }

    private var form: some View {
        Form {
            // The page title and one line on what the page is for, as the page header (Rounds).
            Section {} header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(.primary)
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
            }
            switch page {
            case .general: general
            case .autoApprove: approve
            case .autoMerge: merge
            case .linear: linear
            case .myPRs, .dryRun, .activity, .merged: EmptyView()
            }
        }
        .formStyle(.grouped)
        // Rows and the page title start at 40 pt, as the list sections do: 10 pt more than the grouped box's own 20 pt
        // margin, then its 10 pt inset.
        .contentMargins(.horizontal, 10, for: .scrollContent)
        // Labels and values are not text to copy; a grouped Form makes LabeledContent values selectable.
        .textSelection(.disabled)
    }

    private var summary: String {
        switch page {
        case .general: "How often a pass runs, and how Auto Git starts."
        case .autoApprove: "Approves your teammates' PRs that pass the rules."
        case .autoMerge: "Merges your own PRs when every condition holds."
        case .linear: "Links the Linear keys in My PRs to their issues."
        case .myPRs, .dryRun, .activity, .merged: ""
        }
    }

    /// A text field that saves its draft on Return or focus loss, and shows why a draft was not saved.
    private func committing(_ field: some View, _ s: TextSetting) -> some View {
        field
            .focused($focus, equals: s)
            .onSubmit { model.commit(s) }
    }

    @ViewBuilder private func fieldError(_ s: TextSetting) -> some View {
        if let error = model.fieldErrors[s] { InvalidValueLine(text: error) }
    }

    @ViewBuilder private var general: some View {
        Section {
            LabeledContent {
                // Any value typed in the field, or 1 min steps with the arrows.
                HStack(alignment: .firstTextBaseline) {
                    committing(TextField("Minutes between passes", text: model.text(.interval))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 48), .interval)
                    Text("min")
                    Stepper("Minutes between passes",
                            value: Binding(get: { model.fields.intervalMinutes },
                                           set: { model.discardDraft(.interval); model.change(\.intervalMinutes, $0) }),
                            in: 1...1440)
                        .labelsHidden()
                }
            } label: {
                described("Pass every", "A pass runs each function that is on.")
            }
            fieldError(.interval)
            Toggle(isOn: $model.showPRCount) {
                described("Show open PRs in the menu bar", "Count, and a dot when a PR needs you.")
            }
            Toggle(isOn: $model.showPRsInMenu) {
                described("Show open PRs in the menu", "Lists them in the menu; a click opens one.")
            }
            Toggle(isOn: $model.notify) {
                described("Notify about changes", "One notice when a PR or a pass changes.")
            }
        }
    }

    @ViewBuilder private var approve: some View {
        let off = !model.fields.approve.enabled
        Section {
            Toggle(isOn: model.binding(\.approve.enabled)) {
                described("Approve teammates' PRs", off ? Self.offNote : "Approves PRs from the authors below.")
            }
        }
        Section {
            Toggle(isOn: model.binding(\.approve.skipDrafts)) {
                described("Skip drafts", "Draft PRs are never approved.")
            }
            Toggle(isOn: model.binding(\.approve.requireCIGreen)) {
                described("Require green CI", "Approve only when every check passed.")
            }
            Toggle(isOn: model.binding(\.approve.approveWithoutChecks)) {
                described("Approve PRs with no checks", "A PR with no checks counts as green.")
            }
            .disabled(!model.fields.approve.requireCIGreen)
            LabeledContent {
                committing(TextField("Review body", text: model.text(.reviewBody), prompt: Text("None"), axis: .vertical)
                    .lineLimit(1...3)
                    .settingField(), .reviewBody)
            } label: {
                described("Review body", "A comment on each approval.")
            }
            fieldError(.reviewBody)
        }
        .dimmed(off)
        Group {
            ListEditor(title: "Authors", help: "Approve open PRs from these GitHub users.",
                       placeholder: "GitHub login", items: model.fields.approve.authors, model: model.authors,
                       add: Validation.add(login:to:), save: { try model.save(\.approve.authors, $0) })
            ListEditor(title: "Owners", help: "Only PRs in repos of these organizations. Empty: all.",
                       placeholder: "Organization", items: model.fields.approve.owners, model: model.owners,
                       add: Validation.add(login:to:), save: { try model.save(\.approve.owners, $0) })
            ListEditor(title: "Excluded base branches", help: "PRs into these branches are never approved.",
                       placeholder: "Branch name", items: model.fields.approve.excludeBases, model: model.bases,
                       add: Validation.add(branch:to:), save: { try model.save(\.approve.excludeBases, $0) })
            ListEditor(title: "Skip keywords", help: "PRs with one of these in the title or body are never approved. Any case.",
                       placeholder: "Keyword", items: model.fields.approve.skipKeywords, model: model.keywords,
                       add: Validation.add(keyword:to:), save: { try model.save(\.approve.skipKeywords, $0) })
            ListEditor(title: "Skip paths", help: "PRs that change a matching file are never approved. **/ is any folder, * any name, ! an exception.",
                       placeholder: "**/Migrations/**", items: model.fields.approve.skipPaths, model: model.paths,
                       add: Validation.add(path:to:), save: { try model.save(\.approve.skipPaths, $0) })
        }
        .dimmed(off)
    }

    /// The explanation of a function's switch while it is off: the rows under it stay editable (SET-4).
    private static let offNote = "Off: the settings below have no effect."

    @ViewBuilder private var merge: some View {
        let off = !model.fields.merge.enabled
        Section {
            Toggle(isOn: model.binding(\.merge.enabled)) {
                described("Merge my PRs", off ? Self.offNote : "Merges the PRs in Ready to merge.")
            }
            .help("Merge when not a draft, CI is green, approvals are met, the merge state is clean and no review thread is open.")
        }
        Section {
            Toggle(isOn: model.binding(\.merge.allowWithoutChecks)) {
                described("Merge PRs with no checks", "Off: a PR without checks is not green.")
            }
            LabeledContent {
                committing(TextField("Required label", text: model.text(.requireLabel), prompt: Text("None")).settingField(), .requireLabel)
            } label: {
                described("Required label", "Merge only PRs with this label.")
            }
            fieldError(.requireLabel)
            Toggle(isOn: model.binding(\.merge.deleteBranch)) {
                described("Delete the branch", "After a merge. Off keeps the branch.")
            }
        }
        .dimmed(off)
        ListEditor(title: "Base branches", help: "Merge only PRs into these branches.",
                   placeholder: "Branch name", items: model.fields.merge.bases, model: model.mergeBases,
                   add: Validation.add(branch:to:), save: { try model.save(\.merge.bases, $0) },
                   warning: Self.mergeBasesNote(model.fields.merge.bases),
                   warningIsRisk: model.fields.merge.bases.contains(where: MergeSettings.protectedBases.contains))
            .dimmed(off)
    }

    @ViewBuilder private var linear: some View {
        Section {
            LabeledContent {
                committing(TextField("Workspace", text: model.text(.workspace), prompt: Text("None")).settingField(), .workspace)
            } label: {
                described("Workspace", "Keys open linear.app/<name>. Empty: off.")
            }
            fieldError(.workspace)
        }
        ListEditor(title: "Team keys", help: "Only keys of these teams link. Empty: all teams.",
                   placeholder: "Team key", items: model.fields.linearTeamKeys, model: model.teams,
                   add: Validation.add(teamKey:to:), save: { try model.save(\.linearTeamKeys, $0) })
            .dimmed(model.fields.linearWorkspace.isEmpty)
    }
}

/// A list of strings under its name and explanation, with a text field to add one and the standard + and - buttons.
/// Each add and remove saves at once (SET-5).
struct ListEditor: View {
    let title: String
    let help: String
    let placeholder: String
    let items: [String]
    @Bindable var model: ListEditorModel
    let add: (String, [String]) throws -> [String]
    let save: ([String]) throws -> Void
    var warning: String? = nil
    /// Orange triangle when true, a plain info line when false.
    var warningIsRisk = true

    /// The list is as tall as its rows, from 1 (the empty state) to 6; more rows scroll (SET-4).
    private static let rowHeight: CGFloat = 24
    private var listHeight: CGFloat { CGFloat(min(max(items.count, 1), 6)) * Self.rowHeight }

    var body: some View {
        Section {
            // No control beside it, so the explanation takes the full width.
            described(title, help, column: false)
            List(items, id: \.self, selection: $model.selection) { Text($0) }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .environment(\.defaultMinListRowHeight, Self.rowHeight)
                .frame(height: listHeight)
                // An empty list says so (DESIGN.md P7).
                .overlay { if items.isEmpty { Text("No \(title.lowercased())").foregroundStyle(.secondary) } }
                .onDeleteCommand(perform: remove)
                .accessibilityLabel(title)
            HStack(spacing: 6) {
                // A grouped Form lays a plain TextField out as label and value, with no room for the field.
                TextField(placeholder, text: $model.input, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addInput)
                Button("Add", systemImage: "plus", action: addInput)
                    .labelStyle(.iconOnly)
                    .help("Add \(placeholder.lowercased())")
                    .disabled(model.input.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove", systemImage: "minus", action: remove)
                    .labelStyle(.iconOnly)
                    .help("Remove the selected items")
                    .disabled(model.selection.isEmpty)
            }
            if let warning {
                // A risk needs the user: an orange mark and orange text. A plain note stays secondary.
                Label {
                    Text(warning).foregroundStyle(warningIsRisk ? AnyShapeStyle(RowMark.Tone.needsUser.textColor) : AnyShapeStyle(.secondary))
                } icon: {
                    Image(systemName: warningIsRisk ? "exclamationmark.triangle" : "info.circle")
                        .foregroundStyle(warningIsRisk ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
                .font(.callout)
            }
            if let error = model.error { InvalidValueLine(text: error) }
        }
    }

    private func addInput() {
        do {
            try save(add(model.input, items))
            model.input = ""
            model.error = nil
        } catch {
            model.error = error.localizedDescription
        }
    }

    private func remove() {
        do {
            try save(items.filter { !model.selection.contains($0) })
            model.selection = []
            model.error = nil
        } catch {
            model.error = error.localizedDescription
        }
    }
}

/// Why a value was not saved, under its field. Red mark and red text: a value that is not saved is a failure (SET-5).
/// The value stays in the field to fix.
struct InvalidValueLine: View {
    let text: String

    var body: some View {
        Label {
            Text(text).foregroundStyle(RowMark.Tone.failed.textColor)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
        }
        .font(.callout)
    }
}

extension View {
    /// A text setting: a visible field box, so "None" reads as an empty field and not as a value. It is 160 pt wide
    /// and gives way first in a narrow window, so the label keeps as much of its column as it can (SET-4).
    func settingField() -> some View {
        textFieldStyle(.roundedBorder).labelsHidden().frame(minWidth: 80, idealWidth: 160, maxWidth: 160)
    }

    /// A setting that has no effect now (SET-4): secondary text and grey switches. It stays editable, so the user can
    /// prepare the rules before turning the function on.
    func dimmed(_ on: Bool) -> some View {
        foregroundStyle(on ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .tint(on ? Color.secondary : nil)
    }
}

/// A setting's name and, under it in the secondary colour, what it does. In the label column (`column`), one maximum
/// width on every row keeps the labels one column and the controls another.
@MainActor func described(_ title: String, _ explanation: String, column: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(explanation).font(.callout).foregroundStyle(.secondary)
    }
    .frame(maxWidth: column ? 240 : .infinity, alignment: .leading)
}
