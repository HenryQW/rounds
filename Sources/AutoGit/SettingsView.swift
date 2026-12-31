import AppKit
import CoreFoundation
import Observation
import AutoGitCore
import RoundsUI
import SwiftUI

/// A setting that the user types. It saves when the user presses Return or the field loses focus, not on each key.
enum TextSetting: Hashable {
    case interval, reviewBody, requireLabel, workspace
    case baseLabel(String)
}

@MainActor @Observable
final class SettingsModel {
    /// The settings as saved: each change saves at once (SET-5). Demo mode starts from its placeholder settings.
    private(set) var fields = Demo.isOn ? Demo.config : ConfigFields() {
        // The draft of a label goes with its base: a base that is typed again would show it, and save it.
        didSet { for case .baseLabel(let base) in Array(drafts.keys) + fieldErrors.keys where !fields.merge.bases.contains(base) { discardDraft(.baseLabel(base)) } }
    }
    /// The label of each base that a save of this page removed. A later label does not clear it, because Undo can take that label away.
    private(set) var lostLabels: [String: String] = [:]
    /// The bases that the last save removed with their label, so the next Undo brings both back.
    private(set) var undoRestores: Set<String> = []
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let importURL: URL
    private var doc: ConfigDocument?
    @ObservationIgnored private var storedAtLastLoadOrSave: Any?
    var loadError: String?
    /// The text of a field that the user edits and that is not saved yet; nil shows the saved value.
    var drafts: [TextSetting: String] = [:]
    /// Why the draft of a field was not saved. The field keeps its text.
    var fieldErrors: [TextSetting: String] = [:]
    /// The window's undo manager: Undo and Redo step through the saved changes. The view sets it.
    @ObservationIgnored weak var undoManager: UndoManager?
    private(set) var restores = 0
    @ObservationIgnored var onStagingPauseChange: (MergeSettings) -> Void = { _ in }
    let authors = ListEditorModel()
    let requestAuthors = ListEditorModel()
    let owners = ListEditorModel()
    let repos = ListEditorModel()
    let bases = ListEditorModel()
    let keywords = ListEditorModel()
    let paths = ListEditorModel()
    let teams = ListEditorModel()
    let mergeBases = ListEditorModel()
    /// The setting that Show Setting of a flow chart marks, until it loses the keyboard focus.
    var shown: FlowSetting?
    var editsPaths = false

    init(defaults: UserDefaults = .standard, importing importURL: URL = Paths.oldConfigFileToImport) {
        self.defaults = defaults
        self.importURL = importURL
    }

    private var stored: Any? { defaults.object(forKey: ConfigDocument.defaultsKey) }

    /// Reads the settings again, so a change made outside the app shows when the window opens. Such a change clears
    /// Undo: an undo would write over it. Demo mode reads nothing.
    func load() {
        guard !Demo.isOn else { return }
        do {
            let d = try ConfigDocument.load(from: defaults, importing: importURL)
            doc = d
            storedAtLastLoadOrSave = stored
            if d.fields != fields {
                clearUndo()
                let old = fields.merge
                fields = d.fields
                // What another program removes or labels is not "You removed".
                lostLabels = lostLabels.filter { base, _ in
                    fields.merge.bases.contains(base) ? fields.merge.label(for: base) == nil : !old.bases.contains(base)
                }
            }
            loadError = nil
        } catch {
            doc = nil
            loadError = error.localizedDescription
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
        try save { $0[keyPath: path] = value }
    }

    /// `change` runs on the fields after a reload, so a change made outside the app since the last load or save stays:
    /// the new value goes on top of it.
    func save(_ change: (inout ConfigFields) throws -> Void) throws {
        _ = changedOutside()
        var f = fields
        try change(&f)
        try save(f)
    }

    func save(_ new: ConfigFields) throws {
        let paused = new.merge.stagingPaused
        var pauseOnly = fields
        pauseOnly.merge.stagingPaused = paused
        let changesOnlyStagingPause = paused != fields.merge.stagingPaused && new == pauseOnly
        let valid = changesOnlyStagingPause ? new : try Validation.validate(new, stored: fields)
        guard valid != fields else { return }
        if !Demo.isOn {
            guard let doc else { return }
            self.doc = try changesOnlyStagingPause ? doc.saveStagingPause(paused, to: defaults) : doc.save(valid, to: defaults)
            storedAtLastLoadOrSave = stored
        }
        let old = fields
        fields = valid
        let removed = old.merge.branches.filter { !$0.label.isEmpty && !valid.merge.bases.contains($0.base) }
        for branch in removed { lostLabels[branch.base] = branch.label }
        undoRestores = Set(removed.map(\.base))
        // An undo saves the fields before the change; the undo of that undo is the redo.
        undoManager?.registerUndo(withTarget: self) { $0.restore(old) }
        if old.merge.stagingPaused != valid.merge.stagingPaused { onStagingPauseChange(valid.merge) }
    }

    /// True when the settings changed outside the app since the last load or save. The fields then take the new value,
    /// and Undo clears: its snapshots are older and would write over the change (SET-5).
    private func changedOutside() -> Bool {
        guard !Demo.isOn else { return false }
        guard !Self.samePropertyList(stored, storedAtLastLoadOrSave) else { return false }
        load()
        clearUndo()
        return true
    }

    private func clearUndo() {
        undoManager?.removeAllActions(withTarget: self)
        undoRestores = []
    }

    func pageGoes() {
        clearUndo()
        lostLabels = [:]
    }

    /// Property-list values can compare equal in Foundation even when their stored types differ.
    private static func samePropertyList(_ lhs: Any?, _ rhs: Any?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        let left = lhs as CFTypeRef
        let right = rhs as CFTypeRef
        let type = CFGetTypeID(left)
        guard type == CFGetTypeID(right) else { return false }

        if let left = lhs as? NSDictionary, let right = rhs as? NSDictionary {
            return left.count == right.count && left.allKeys.allSatisfy { key in
                samePropertyList(left.object(forKey: key), right.object(forKey: key))
            }
        }
        if let left = lhs as? [Any], let right = rhs as? [Any] {
            return left.count == right.count && zip(left, right).allSatisfy { samePropertyList($0.0, $0.1) }
        }
        if type == CFNumberGetTypeID(), let left = lhs as? NSNumber, let right = rhs as? NSNumber {
            guard CFNumberIsFloatType(left as CFNumber) == CFNumberIsFloatType(right as CFNumber) else { return false }
        }
        return CFEqual(left, right)
    }

    /// Undo and Redo: saves `old` again and drops the drafts, so each field shows the value that it saves. After a
    /// change made outside the app it writes nothing.
    private func restore(_ old: ConfigFields) {
        restores += 1
        undoRestores = []
        drafts = [:]
        fieldErrors = [:]
        guard !changedOutside() else { return }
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
            case .baseLabel(let base): self.fields.merge.label(for: base) ?? ""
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
            case .baseLabel(let base): try save { $0.merge.setLabel(text, for: base) }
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

/// One House Rules settings page (D50). While House Rules is off, it is the switch alone, on the Schedule page,
/// and no model is made.
public struct AutoGitSettings: View {
    private let page: AutoGitSettingsPage
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    public init(page: AutoGitSettingsPage) { self.page = page }

    public var body: some View {
        if Demo.isOn ? Demo.showsAutoGit : stored {
            SettingsView(model: AutoGitModel.shared.settings, workflow: AutoGitModel.shared.workflow, content: .page(page))
        } else {
            SettingsPageForm(AutoGitSettingsPage.autoGit.title, AutoGitSettingsPage.autoGit.summary) { EnableSection() }
        }
    }
}

/// The House Rules group of the Tickets page (SET-9): the Linear workspace and teams of the pull
/// request links, under the Linear row, so Linear has one set-up. Nothing while House Rules is off, and no model then.
public struct AutoGitLinearSettings: View {
    private let connected: String?
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    /// - Parameter connectedWorkspace: the workspace of the Linear key that is connected in Rounds; nil with none.
    public init(connectedWorkspace: String?) { connected = connectedWorkspace }

    public var body: some View {
        if Demo.isOn ? Demo.showsAutoGit : stored {
            SettingsView(model: AutoGitModel.shared.settings, workflow: AutoGitModel.shared.workflow, content: .linear(connected: connected))
        }
    }
}

/// The House Rules group of the Notifications page (NTF-1): the switch of the pull request notice.
/// On by default, applies at once and is kept across launches; demo mode shows it on and saves nothing. Nothing while
/// House Rules is off.
public struct AutoGitNotificationSettings: View {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false
    @AppStorage(Notifier.key) private var notify = true

    public init() {}

    public var body: some View {
        if Demo.isOn ? Demo.showsAutoGit : stored {
            Section {
                Toggle(isOn: Binding(get: { Demo.isOn || notify }, set: { if !Demo.isOn { notify = $0 } })) {
                    described("Notify about changes", "One notice when a PR or a pass changes.")
                }
            } header: {
                Text("Pull requests")
            }
        }
    }
}

/// The switch that turns House Rules on (GEN-2). Demo mode reads and saves no setting.
struct EnableSection: View {
    @AppStorage(AutoGitFeature.enabledKey) private var stored = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { Demo.isOn ? Demo.showsAutoGit : stored }, set: { on in
                guard !Demo.isOn else { return }
                stored = on
                // The pull requests that need you come into Last Call, or leave it.
                AutoGitAttention.noteChange()
            })) {
                described("House Rules", "Your PRs that need you show in Last Call. Nothing runs until you click Start.")
            }
        }
    }
}

struct SettingsView: View {
    private static func activeMergeBranches(_ m: MergeSettings) -> [MergeBranch] {
        guard m.isStagingPaused else { return m.branches }
        return m.branches.filter { $0.base != MergeSettings.stagingBase }
    }

    /// The settings keep one entry for each name in any case, so "Main" beside "main" would lose a base or a label at the next load.
    private static func addBase(_ input: String, to list: [String]) throws -> [String] {
        let new = try Validation.add(branch: input, to: list)
        if let same = list.first(where: { $0.caseInsensitiveCompare(new.last!) == .orderedSame }) { throw ConfigError.duplicate(same) }
        return new
    }

    static func mergeBasesNote(_ m: MergeSettings) -> String? {
        guard !m.bases.isEmpty else { return "Empty: none. Auto Merge merges nothing until you add a base branch." }
        let active = activeMergeBranches(m)
        guard !active.isEmpty else { return nil }
        let open = active.filter(\.label.isEmpty).map(\.base)
        let labelled = active.filter { !$0.label.isEmpty }.map { "\($0.base) needs the label \($0.label)." }
        let head = open.isEmpty ? [] : ["Auto Merge merges PRs into \(ListFormatter.localizedString(byJoining: open)) without you."]
        return (head + labelled).joined(separator: " ")
    }

    /// What the view shows: one page of the House Rules section, or the Linear group of the Tickets page (SET-9).
    enum Content: Hashable {
        case page(AutoGitSettingsPage)
        case linear(connected: String?)
    }

    @Bindable var model: SettingsModel
    let workflow: WorkflowModel
    let content: Content
    @Environment(\.undoManager) private var undoManager
    /// The text field that has focus; when it loses focus, its draft saves.
    @FocusState private var focus: TextSetting?
    @FocusState private var shownFocus: FlowSetting?
    @AccessibilityFocusState private var spoken: FlowSetting?
    private var place: FlowFocus { FlowFocus(shown: model.shown, keyboard: $shownFocus, spoken: $spoken) }

    init(model: SettingsModel, workflow: WorkflowModel, content: Content) {
        _model = Bindable(model)
        self.workflow = workflow
        self.content = content
    }

    /// One House Rules settings page (D50), or the House Rules rows of the Tickets page. Each change saves at
    /// once (SET-5).
    var body: some View {
        switch content {
        case .page(let page):
            lifecycle(VStack(spacing: 0) {
                if let error = model.loadError {
                    // The switch stays: a file that cannot be read must not keep the user from turning House Rules off.
                    SettingsPageForm(page.title, page.summary) {
                        if page == .autoGit { EnableSection() }
                        Section {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        } header: {
                            Text("Cannot Read Settings")
                        }
                    }
                } else {
                    form(page)
                }
            })
            // Each page is a new view: `lifecycle` saves the drafts and clears Undo when the page changes, not only when House Rules goes.
            .id(page)
        case .linear(let connected): linear(connected)
        }
    }

    /// Reads the file when the view shows, saves the draft of a field that loses focus, and saves every draft when the
    /// view goes.
    private func lifecycle(_ view: some View) -> some View {
        view
            .onAppear {
                model.undoManager = undoManager
                model.load()
            }
            .onChange(of: focus) { old, _ in if let old { model.commit(old) } }
            // A field that keeps the focus has an Undo of its own, which would then show a text that is not saved.
            .onChange(of: model.restores) { focus = nil }
            .onDisappear {
                model.shown = nil
                model.commitDrafts()
                // Undo belongs to this page: on another page, Command-Z would change a setting that the user cannot see.
                model.pageGoes()
            }
    }

    @ViewBuilder private func form(_ page: AutoGitSettingsPage) -> some View {
        let form = ScrollViewReader { scroll in
            SettingsPageForm(page.title, page.summary) {
                switch page {
                case .autoGit:
                    EnableSection()
                    general
                case .autoApprove:
                    approve
                case .autoMerge:
                    merge
                case .workflow:
                    Section { FlowChartView(.workflow(model.fields), state: workflow.chart) { show($0, scroll) } }
                    WorkflowSection(model: workflow, settings: model, focus: place)
                }
            }
            .onChange(of: shownFocus) { _, new in if let new { scrollAndSpeak(new, scroll) } else { model.shown = nil } }
        }
        switch page {
        case .workflow: form.workflowPage(workflow, settings: model)
        case .autoApprove:
            form.task { await workflow.loadBots() }
                .task { await workflow.watch() }
                .sheet(isPresented: $model.editsPaths) { PathsSheet(settings: model) }
                // The model outlives the page, so an open sheet would come back with it.
                .onDisappear { model.editsPaths = false }
        case .autoGit, .autoMerge: form
        }
    }

    /// Show Setting of a flow chart (SET-13).
    private func show(_ name: String, _ scroll: ScrollViewProxy) {
        guard let setting = FlowSetting(rawValue: name) else { return }
        scroll.scrollTo(setting, anchor: .center)
        model.shown = setting
        scrollAndSpeak(setting, scroll)
    }

    /// After the keyboard focus, which moves VoiceOver and can scroll the setting under the top bar.
    private func scrollAndSpeak(_ place: FlowSetting, _ scroll: ScrollViewProxy) {
        DispatchQueue.main.async {
            spoken = place
            scroll.scrollTo(place, anchor: .center)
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
                described("Pass every", "A pass runs each rule that is on.")
            }
            fieldError(.interval)
        } footer: {
            if !Demo.isOn { Text("The rules are saved in the Rounds settings, under the key houseRules.") }
        }
    }

    @ViewBuilder private var approve: some View {
        let rule = AutoReviewRule(model.fields), steps = AutoReviewRule.Step.allCases
        Section {
            Toggle(isOn: model.binding(\.approve.enabled)) { described("Review teammates' PRs", rule.state, column: false) }
                .accessibilityLabel("Review teammates' PRs")
        }
        Section {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(steps, id: \.self) { step in
                    RuleStepView(rule[step], next: step == steps.last ? nil : rule.steps[step.rawValue + 1]) { rows(of: step) }
                }
            }
            .dimmed(!model.fields.approve.enabled)
        }
    }

    @ViewBuilder private func rows(of step: AutoReviewRule.Step) -> some View {
        let s = model.fields.approve, asksBot = !s.reviewer.isEmpty
        switch step {
        case .who:
            names("Authors", "None. Type a GitHub login.", \.approve.authors, model.authors, Validation.add(login:to:)) {
                help(asksBot ? "One review per commit and base. After it, only when the bot asked for changes." : "Each open PR, until you review it.")
            }
            names("On request", "None. Type a GitHub login.", \.approve.requestAuthors, model.requestAuthors, Validation.add(login:to:), isDimmed: !asksBot) {
                if asksBot {
                    help("Each time you are asked by name, not by team, if the PR needs your review.")
                } else {
                    note("No effect while House Rules approves by itself. Pick Ask a Bot to Review It.")
                }
            }
        case .place:
            names("Owners", "All. Type an organization.", \.approve.owners, model.owners, Validation.add(login:to:)) {
                if s.owners.isEmpty { note("Empty: all. Repositories of every owner count, personal accounts too.") } else { help("Only PRs in repos of these organizations. Empty: all.") }
            }
            names("Repositories", "All. Type owner/name or owner/*.", \.approve.repos, model.repos, Validation.add(repo:to:)) {
                if s.repos.isEmpty { note("Empty: all. Every repository of the owners counts.") } else { help("Only PRs in these. Empty: all. Owners applies too.") }
            }
        case .skip:
            toggle("Draft PR", \.approve.skipDrafts)
            names("PR into branch", "Off. Type a branch name.", \.approve.excludeBases, model.bases, Validation.add(branch:to:)) {}
            names("Keyword", "Off. Type a keyword.", \.approve.skipKeywords, model.keywords, Validation.add(keyword:to:)) {
                help("In the title or body, in any case.")
            }
            if !asksBot { paths("Skip paths", "PRs that change a matching file are never approved.") }
        case .when:
            toggle("Green CI", \.approve.requireCIGreen, "\(asksBot ? "Review" : "Approve") only when every check passed.")
            toggle("No checks", \.approve.approveWithoutChecks, "A PR with no checks counts as green.").disabled(!s.requireCIGreen)
        case .then:
            RuleRow("Action") { ReviewerAction(model: workflow, settings: model) }
            if asksBot {
                paths("Risk paths", "They stop no PR. The bot gets at most 20 matching file names for each PR.")
            } else {
                RuleRow("Review body") {
                    committing(TextField("Review body", text: model.text(.reviewBody), prompt: Text("None"), axis: .vertical)
                        .lineLimit(1...3).textFieldStyle(.roundedBorder).labelsHidden(), .reviewBody)
                    fieldError(.reviewBody)
                    help("A comment on each approval.")
                }
            }
        }
    }

    private func names(_ title: String, _ placeholder: String, _ path: WritableKeyPath<ConfigFields, [String]>, _ list: ListEditorModel,
                       _ add: @escaping (String, [String]) throws -> [String], isDimmed: Bool = false, rule: KeyPath<ConfigFields, Bool> = \.approve.enabled,
                       @ViewBuilder under: () -> some View) -> some View {
        let isDimmed = isDimmed || !model.fields[keyPath: rule]
        return RuleRow(title) {
            TokenList(title: title, placeholder: placeholder, path: path, add: add, settings: model, model: list, isDimmed: isDimmed)
            under()
        }
        .dimmed(isDimmed)
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<ConfigFields, Bool>, _ explanation: String = "") -> some View {
        RuleRow(title) {
            HStack(spacing: Space.xs) {
                Toggle(title, isOn: model.binding(path)).labelsHidden().toggleStyle(.switch).controlSize(.small)
                if !explanation.isEmpty { help(explanation) }
            }
        }
    }

    private func paths(_ title: String, _ explanation: String) -> some View {
        let count = model.fields.approve.skipPaths.count
        return RuleRow(title) {
            HStack(spacing: Space.xs) {
                Text(count == 0 ? "None" : "\(count) pattern\(count == 1 ? "" : "s")")
                Button("Edit…") { model.editsPaths = true }.accessibilityLabel("Edit \(title)")
            }
            help(explanation)
        }
    }

    private func help(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String, isRisk: Bool = false) -> some View {
        Label {
            Text(text).foregroundStyle(isRisk ? AnyShapeStyle(RowMark.Tone.needsUser.textColor) : AnyShapeStyle(.secondary))
        } icon: {
            Image(systemName: isRisk ? "exclamationmark.triangle" : "info.circle").foregroundStyle(isRisk ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    /// The name of a row is hidden from VoiceOver, so a fixed text says it.
    private func fixed(_ row: String, _ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true).accessibilityLabel("\(row): \(text)")
    }

    /// The explanation of a rule's switch while it is off: the rows under it stay editable (SET-4).
    nonisolated static let offNote = "Off: the settings below have no effect."

    @ViewBuilder private var merge: some View {
        let rule = AutoMergeRule(model.fields), steps = AutoMergeRule.Step.allCases
        Section {
            Toggle(isOn: model.binding(\.merge.enabled)) { described("Merge my PRs", rule.state, column: false) }
                .accessibilityLabel("Merge my PRs")
        }
        Section {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(steps, id: \.self) { step in
                    RuleStepView(rule[step], next: step == steps.last ? nil : rule.steps[step.rawValue + 1]) { rows(of: step) }
                }
            }
            .dimmed(!model.fields.merge.enabled)
        }
    }

    @ViewBuilder private func rows(of step: AutoMergeRule.Step) -> some View {
        let s = model.fields.merge
        switch step {
        case .who:
            RuleRow("Authors") {
                fixed("Authors", "Only you").padding(.top, 4)
                help("Each of your open PRs, by itself.")
            }
        case .place:
            names("Base branches", "None. Type a branch name.", \.merge.bases, model.mergeBases, Self.addBase, rule: \.merge.enabled) {
                if let text = Self.mergeBasesNote(s) {
                    note(text, isRisk: Self.activeMergeBranches(s).contains { MergeSettings.protectedBases.contains($0.base) && $0.label.isEmpty })
                }
                lostLabels
            }
            if !s.bases.isEmpty { RuleRow("Label by base") { labelsByBase } }
            if s.bases.contains(MergeSettings.stagingBase) {
                RuleRow("Staging") {
                    HStack(spacing: Space.xs) {
                        fixed("Staging", "Automatic merges: \(s.stagingPaused ? "Paused" : "Active")")
                        Button(s.stagingPaused ? "Resume Staging" : "Pause Staging") { model.change(\.merge.stagingPaused, !s.stagingPaused) }
                    }
                    help("Applies only to the staging base branch.")
                }
            }
        case .when:
            RuleRow("Green CI") {
                HStack(spacing: Space.xs) {
                    fixed("Green CI", "Always")
                    help("Merge only when every check passed.")
                }
            }
            toggle("No checks", \.merge.allowWithoutChecks, s.allowWithoutChecks ? "A PR with no checks counts as green." : "Off: a PR without checks is not green.")
            RuleRow("Also needed") {
                fixed("Also needed", "Approved, not a draft, clean merge state, no open review thread").padding(.top, 4)
                help("A thread on outdated code does not count. A repo that needs no review gives no approval, so its PRs stay open.")
            }
            RuleRow("Required label") {
                committing(TextField("Required label", text: model.text(.requireLabel), prompt: Text("None")).settingField(), .requireLabel)
                fieldError(.requireLabel)
                help("Only PRs with this label, into each base branch.")
            }
        case .then:
            RuleRow("Action") {
                fixed("Action", "Merge it with the method of the repo").padding(.top, 4)
                help("When GitHub refuses the merge, the PR stays open.")
            }
            toggle("Delete branch", \.merge.deleteBranch, "After the merge. Off keeps the branch.")
        }
    }

    private var lostLabels: some View {
        let s = model.fields.merge
        return ForEach(model.lostLabels.sorted { $0.key < $1.key }, id: \.key) { base, label in
            if !s.bases.contains(base) {
                // Command-Z takes back typed text first.
                let undoes = model.undoRestores.contains(base) && model.mergeBases.input.isEmpty && model.drafts.isEmpty && focus == nil
                note("You removed \(base) and its label \(label)." + (undoes ? " Command-Z brings back both." : ""))
            } else if s.label(for: base) == nil {
                let merges = !(s.isStagingPaused && base == MergeSettings.stagingBase)
                note("\(base) had the label \(label) and has no label now." + (merges ? " Auto Merge merges into it without you." : ""), isRisk: true)
            }
        }
    }

    @ViewBuilder private var labelsByBase: some View {
        let s = model.fields.merge
        Grid(alignment: .leading, horizontalSpacing: Space.sm, verticalSpacing: Space.xxs) {
            ForEach(s.bases, id: \.self) { base in
                GridRow {
                    Text(base).foregroundStyle(s.enabled ? AnyShapeStyle(TagColor(name: base).branchText) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                    BaseLabelCell(label: model.text(.baseLabel(base)).wrappedValue, editing: focus == .baseLabel(base)) {
                        committing(TextField("Label for \(base)", text: model.text(.baseLabel(base)), prompt: Text("No label"))
                            .labelsHidden().textFieldStyle(.roundedBorder), .baseLabel(base))
                    }
                    .frame(width: 160)
                }
                if model.fieldErrors[.baseLabel(base)] != nil { fieldError(.baseLabel(base)).gridCellColumns(2) }
            }
        }
        help("A PR into the branch needs this label too.")
    }

    /// The Linear group of the Tickets page (SET-9). The workspace of a connected Linear key is the workspace of the
    /// links, so the field shows only with no connected key. The header shows in each state of the group, so it has the
    /// lifecycle of the settings.
    private func linear(_ connected: String?) -> some View {
        Section {
            if let error = model.loadError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else {
                if connected == nil {
                    linearRow("Workspace", "Keys open linear.app/<name>. Empty: off.") {
                        committing(TextField("Workspace", text: model.text(.workspace), prompt: Text("None")).settingField(), .workspace)
                        fieldError(.workspace)
                    }
                }
                let isDimmed = LinearKeys.workspace(connected: connected, saved: model.fields.linearWorkspace).isEmpty
                linearRow("Team keys", "Only keys of these teams link. Empty: all teams.") {
                    TokenList(title: "Team keys", placeholder: "All. Type a team key.", path: \.linearTeamKeys, add: Validation.add(teamKey:to:),
                              settings: model, model: model.teams, isDimmed: isDimmed)
                    if !isDimmed, model.fields.linearTeamKeys.isEmpty { note("Empty: all. The keys of every team link.") }
                }
                .dimmed(isDimmed)
            }
        } header: {
            lifecycle(Text("Linear keys in My PRs"))
                // The Workspace field comes or goes: its draft saves, and Undo cannot change it out of sight.
                .onChange(of: connected == nil) {
                    model.commitDrafts()
                    model.pageGoes()
                }
        }
    }

    private func linearRow(_ title: String, _ explanation: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
            described(title, explanation)
            VStack(alignment: .leading, spacing: Space.xxs) { field() }.frame(maxWidth: .infinity, alignment: .leading)
        }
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
    /// More rows scroll (SET-4).
    var maxRows = 6

    /// The list is as tall as its rows, from 1 (the empty state) to `maxRows`.
    private static let rowHeight: CGFloat = 24
    private var listHeight: CGFloat { CGFloat(min(max(items.count, 1), maxRows)) * Self.rowHeight }

    var body: some View {
        ScrollViewReader { list in
            VStack(alignment: .leading, spacing: Space.sm) {
                // No control beside it, so the explanation takes the full width.
                described(title, help, column: false)
                editor(list)
            }
        }
    }

    func section() -> some View {
        Section {
            EmptyView()
        } footer: {
            // A grouped Form turns off the scrolling of a list in its rows, and no modifier turns it on. The footer is not
            // a row, so the list is there, in a box that looks like one.
            GroupBox { padding(Space.xxs) }.font(.body)
            // A footer is inset by 10 pt and has 20 pt under it; the rows of a Form are not and have not.
            .padding(EdgeInsets(top: 0, leading: -10, bottom: -20, trailing: -10))
        }
    }

    @ViewBuilder private func editor(_ list: ScrollViewProxy) -> some View {
        List(items, id: \.self, selection: $model.selection) { Text($0) }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .environment(\.defaultMinListRowHeight, Self.rowHeight)
            // Outside a form row the bordered style of a List draws no border.
            .border(.separator)
            .frame(height: listHeight)
            // An added item has no row to scroll to until the list has the new items.
            .onChange(of: items) { if let item = items.last, model.selection == [item] { list.scrollTo(item) } }
            // An empty list says so (DESIGN.md P7).
            .overlay { if items.isEmpty { Text("No \(title.lowercased())").foregroundStyle(.secondary) } }
            .onDeleteCommand(perform: remove)
            .accessibilityLabel(title)
        HStack(spacing: 6) {
            TextField(placeholder, text: $model.input, prompt: Text(placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit { addInput(list) }
            ControlGroup {
                Button("Add", systemImage: "plus") { addInput(list) }
                    .help("Add \(placeholder.lowercased())")
                    .disabled(model.input.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove", systemImage: "minus", action: remove)
                    .help("Remove the selected items")
                    .disabled(model.selection.isEmpty)
            }
            .labelStyle(.iconOnly)
            .fixedSize()
        }
        if let error = model.error { InvalidValueLine(text: error) }
    }

    private func addInput(_ list: ScrollViewProxy) {
        do {
            let new = try add(model.input, items)
            try save(new)
            model.input = ""
            model.error = nil
            model.selection = Set(new.suffix(1))
        } catch {
            model.error = error.localizedDescription
            if case ConfigError.duplicate(let s) = error,
               let item = items.first(where: { $0 == s }) ?? items.first(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
                model.selection = [item]
                list.scrollTo(item)
            }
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

/// The Risk paths or the Skip paths of Auto Review: too many and too long for a field of the page.
private struct PathsSheet: View {
    let settings: SettingsModel
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let asksBot = !settings.fields.approve.reviewer.isEmpty
        VStack(alignment: .leading, spacing: Space.md) {
            ListEditor(title: asksBot ? "Risk paths" : "Skip paths",
                       help: "\(asksBot ? "They stop no PR. The bot gets at most 20 matching file names for each PR." : "PRs that change a matching file are never approved.") **/ is any folder, * any name, ! an exception.",
                       placeholder: "**/Migrations/**", items: settings.fields.approve.skipPaths, model: settings.paths,
                       add: Validation.add(path:to:), save: { try settings.save(\.approve.skipPaths, $0) }, maxRows: 8)
            HStack {
                Spacer()
                Button("Done") { settings.editsPaths = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(Space.lg)
        .frame(width: 480)
        // The sheet is a window with an undo manager of its own, for the text that the user types. The saved changes are in
        // that of the page.
        .onCommand(Selector(("undo:"))) { manager?.undo() }
        .onCommand(Selector(("redo:"))) { manager?.redo() }
    }

    private var manager: UndoManager? { settings.paths.input.isEmpty ? settings.undoManager : undoManager }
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
    /// prepare the settings before turning the rule on.
    func dimmed(_ on: Bool) -> some View {
        foregroundStyle(on ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .tint(on ? Color.secondary : nil)
    }
}
