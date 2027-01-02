import AppKit
import AutoGitCore
import Charts
import Observation
import RoundsUI
import SwiftUI

/// Merged: how many PRs the user merged, per week and per repo (MGD-1). The merges come from GitHub search and stay in
/// the record; a fetch asks only the spans that the record lacks (MGD-3).
@MainActor @Observable
final class MergedModel {
    /// A change reads the record again and fetches only a missing older span.
    var range = MergedRange.days90 { didSet { if range != oldValue { rangeChanged() } } }
    /// The repo that the numbers and the week chart show; nil shows every repo.
    var repo: String?
    /// The repo row under the pointer, which then shows the grey hover fill.
    var hovered: String?
    /// The width of the repo list, for its name column.
    var listWidth: CGFloat = 0
    private(set) var prs: [MergedPR] = []
    /// What the record covers; nil before the first fetch.
    private(set) var span: MergedSpan?
    private(set) var loading = false
    private(set) var error: String?
    /// A gh problem (GH-2) from the last fetch; nil when it worked.
    private(set) var problem: GitHubState?
    /// The end of the range at the last read.
    private(set) var now = Date()
    @ObservationIgnored private let store: SharedStore
    /// Opening the page fetches when the last fetch of the recent merges is older than this.
    static let maxAge: TimeInterval = 3600

    init(store: SharedStore) {
        self.store = store
    }

    var from: Date { range.start(now: now) }

    var stats: MergedStats { MergedStats(prs, from: from, to: now, repo: repo, calendar: .current) }

    func open() {
        load()
        if let span, Date().timeIntervalSince(span.until) < Self.maxAge {
            if from < span.since { Task { await fetch(recent: false) } }
        } else {
            Task { await fetch(recent: true) }
        }
    }

    /// Refresh (Command-R) always fetches.
    func refresh() async {
        await fetch(recent: true)
    }

    /// A click on a repo row shows only that repo; a second click shows every repo again.
    func toggle(_ name: String) {
        repo = repo == name ? nil : name
    }

    /// The repo's merged PRs in the range on github.com.
    func openOnGitHub(_ name: String) {
        if let url = MergedSearch.webURL(repo: name, from: from) { NSWorkspace.shared.open(url) }
    }

    private func rangeChanged() {
        load()
        if span == nil || from < span!.since { Task { await fetch(recent: span == nil) } }
    }

    private func load() {
        now = Date()
        do {
            let s = try store.get()
            span = try s.mergedSpan()
            prs = try s.mergedPRs(from: from, to: now)
        } catch {
            self.error = "Cannot read the record: \(error.localizedDescription)"
        }
    }

    private func fetch(recent: Bool) async {
        guard !loading else { return }
        loading = true
        let saved = await fetchOnce(recent: recent)
        loading = false
        // The range grew while the fetch ran: fetch the older span it now needs.
        if saved, let span, range.start(now: Date()) < span.since { await fetch(recent: false) }
    }

    /// One fetch of the windows that the record lacks, saved with the span it asked. Returns true when it saved.
    private func fetchOnce(recent: Bool) async -> Bool {
        let started = Date()
        let windows = MergedSearch.windows(from: range.start(now: started), now: started, stored: span, recent: recent)
        guard let first = windows.first else { return false }
        let f = await GitHub.fetchMerged(windows)
        problem = f.state
        guard let prs = f.prs else {
            error = f.error
            return false
        }
        let covering = DateInterval(start: windows.map(\.start).min() ?? first.start, end: windows.map(\.end).max() ?? first.end)
        guard store.write({ try $0.saveMerged(prs, covering: covering, at: Date()) }) != nil else { return false }
        error = nil
        load()
        return true
    }
}

/// Merged (D22): the numbers, the merges a week and the merges a repo. A click on a repo filters the numbers and the
/// week chart; Return or a double-click opens the repo's merged PRs on GitHub.
struct MergedPage: View {
    @Bindable var model: MergedModel
    @FocusState private var reposFocused: Bool
    @Environment(\.colorScheme) private var scheme
    /// The colour that means "merged" on every page.
    private static let merged = Color(nsColor: .systemPurple)

    var body: some View {
        let stats = model.stats
        content(stats)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let error = model.error { ErrorLine(text: error) }
            }
            .toolbar {
                // With no window title, the buttons would go to the left.
                ToolbarSpacer(.flexible)
                if model.loading {
                    ToolbarItem(placement: .primaryAction) { ProgressView().controlSize(.small).padding(.horizontal, Space.xs) }
                }
                ToolbarItem(placement: .primaryAction) {
                    Picker("Range", selection: $model.range) {
                        ForEach(MergedRange.allCases, id: \.self) { Text($0.title).accessibilityLabel($0.phrase).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    // No .fixedSize(): the toolbar then moves the picker 12 pt after the first resize (D44).
                    .help("Show the merges of the last 30 days, 90 days or 1 year")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .keyboardShortcut("r")
                        .disabled(model.loading)
                        .help("Load the merged PRs again (⌘R)")
                }
            }
            .onAppear { model.open() }
    }

    private func subtitle(_ stats: MergedStats) -> String {
        if let repo = model.repo { return "\(repo) · \(stats.total) in \(model.range.phrase)" }
        guard let until = model.span?.until else { return "" }
        // Old data says when it is from (DESIGN.md P7).
        let time = Calendar.current.isDateInToday(until) ? until.formatted(date: .omitted, time: .shortened)
            : until.formatted(date: .abbreviated, time: .shortened)
        return "Updated \(time)"
    }

    @ViewBuilder
    private func content(_ stats: MergedStats) -> some View {
        if model.problem == nil, model.span != nil, !stats.repos.isEmpty {
            SettingsPageForm(Page.merged.title, subtitle(stats)) {
                Section { numbers(stats).padding(.vertical, Space.xxs) }
                Section { weekChart(stats) }
                Section { repoList(stats) }
            }
        } else {
            VStack(spacing: 0) {
                PageTop(Page.merged.title, subtitle(stats))
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if let problem = model.problem {
            GitHubProblemView(state: problem)
        } else if model.span == nil {
            if model.error == nil {
                ProgressView()
            } else {
                ContentUnavailableView("Merged PRs Not Loaded", systemImage: Page.merged.symbol,
                                       description: Text("Refresh loads them again."))
            }
        } else {
            ContentUnavailableView("No Merged PRs", systemImage: Page.merged.symbol,
                                   description: Text("You merged no PRs in the last \(model.range.phrase)."))
        }
    }

    // MARK: Numbers

    private func numbers(_ stats: MergedStats) -> some View {
        HStack(alignment: .top, spacing: Space.xl) {
            PageNumber("\(stats.total)", "merged")
            // With a repo filter the repo count is always 1, and the subtitle names the repo.
            if model.repo == nil { PageNumber("\(stats.repoCount)", stats.repoCount == 1 ? "repo" : "repos") }
            PageNumber(stats.medianOpen.map(MergedStats.durationText) ?? "None", "median open to merge")
            PageNumber(stats.perWeek.formatted(.number.precision(.fractionLength(stats.perWeek < 10 ? 1 : 0))), "per week")
        }
    }

    // MARK: Week chart

    private func weekChart(_ stats: MergedStats) -> some View {
        VStack(alignment: .leading, spacing: PageLayout.header) {
            CardHeading(model.repo.map { "Merged per week · \($0)" } ?? "Merged per week")
            Chart(stats.weeks) { week in
                // A part week (the first or the current one) is lighter, so its low count does not read as a slow week.
                BarMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value("Merged", week.count))
                    // 40 % of the purple is almost the dark background, so a part week is 60 % there.
                    .foregroundStyle(Self.merged.opacity(!week.isPart ? 1 : scheme == .dark ? 0.6 : 0.4))
                    .accessibilityLabel("Week of \(week.start.formatted(date: .abbreviated, time: .omitted))"
                        + (week.partText.map { ". \($0)" } ?? ""))
                    .accessibilityValue("\(week.count) merged")
            }
            .chartOverlay { proxy in
                // A chart mark has no tooltip: a clear area over each part week's slot carries it.
                GeometryReader { geo in
                    if let plot = proxy.plotFrame.map({ geo[$0] }) {
                        ForEach(stats.weeks.filter(\.isPart)) { week in
                            if let x0 = proxy.position(forX: week.start),
                               let x1 = proxy.position(forX: week.start.addingTimeInterval(7 * 86_400)) {
                                Rectangle().fill(.clear).contentShape(Rectangle())
                                    .frame(width: max(x1 - x0, 1), height: plot.height)
                                    .position(x: plot.minX + (x0 + x1) / 2, y: plot.midY)
                                    .help(week.partText ?? "")
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .frame(height: 160)
            .accessibilityLabel("Merged per week")
            .accessibilityValue(stats.weeks.map { "\($0.start.formatted(.dateTime.day().month(.abbreviated))): \($0.count)" }
                .joined(separator: ", "))
        }
    }

    // MARK: Repo list

    private func repoList(_ stats: MergedStats) -> some View {
        let names = stats.repos.compactMap(\.repo)
        let most = stats.repos.map(\.count).max() ?? 1
        // As wide as the longest name (semibold, as a selected row), so all bars start at one edge.
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let nameWidth = Self.nameWidth(longest: ceil(stats.repos.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0), list: model.listWidth)
        return VStack(alignment: .leading, spacing: PageLayout.header) {
            CardHeading("Merged per repo")
            VStack(spacing: Space.xs) {
                ForEach(stats.repos) { repoRow($0, most: most, nameWidth: nameWidth) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.listWidth = $0 }
            .focusable()
            .focused($reposFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, names) }
            .onKeyPress(.upArrow) { move(-1, names) }
            .onKeyPress(.return) {
                guard let repo = model.repo else { return .ignored }
                model.openOnGitHub(repo)
                return .handled
            }
            .onKeyPress(.escape) {
                guard model.repo != nil else { return .ignored }
                model.repo = nil
                return .handled
            }
        }
    }

    /// Half of the list at most, so the bars keep their room; 160 pt in a narrow window.
    static func nameWidth(longest: CGFloat, list: CGFloat) -> CGFloat { min(longest, max(160, (list / 2).rounded(.down))) }

    /// The arrow keys move the repo filter through the named repos.
    private func move(_ step: Int, _ names: [String]) -> KeyPress.Result {
        guard !names.isEmpty else { return .ignored }
        let index = model.repo.flatMap { names.firstIndex(of: $0) }.map { $0 + step } ?? (step > 0 ? 0 : names.count - 1)
        model.repo = names[min(max(index, 0), names.count - 1)]
        return .handled
    }

    /// One repo: its name, a bar and its count. The bar is purple, and grey for the "N more" row and, while a repo
    /// filter is on, for the other repos (DESIGN.md P4). The "N more" row does not react to a click.
    @ViewBuilder
    private func repoRow(_ r: MergedStats.Repo, most: Int, nameWidth: CGFloat) -> some View {
        let selected = r.repo != nil && model.repo == r.repo
        let purple = r.repo != nil && (model.repo == nil || selected)
        let line = HStack(spacing: 12) {
            Text(r.label)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: nameWidth, alignment: .leading)
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 2) // style-ok: a 10 pt bar; a radius of 4 makes it a pill
                    .fill(purple ? AnyShapeStyle(Self.merged) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                    .frame(width: max(2, g.size.width * CGFloat(r.count) / CGFloat(max(most, 1))))
            }
            .frame(height: 10)
            Text("\(r.count)").monospacedDigit().frame(minWidth: 32, alignment: .trailing)
        }
        .padding(4)
        if let name = r.repo {
            line
                .hoverFill(model.hovered == name)
                // The name and the count stay on the edges of the card, and the fill goes past them.
                .padding(.horizontal, -4)
                .contentShape(.rect)
                .onTapGesture {
                    model.toggle(name)
                    reposFocused = true
                }
                // A double-click opens the repo with its filter on, whatever the two single clicks did.
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    model.repo = name
                    model.openOnGitHub(name)
                })
                .onHover { inside in
                    if inside { model.hovered = name } else if model.hovered == name { model.hovered = nil }
                }
                .contextMenu {
                    Button(selected ? "Show All Repos" : "Show Only \(name)") { model.toggle(name) }
                    Button("Open Merged PRs on GitHub") { model.openOnGitHub(name) }
                }
                .help("Show only \(name); double-click to open its merged PRs on GitHub")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(name), \(r.count) merged")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.toggle(name) }
                .accessibilityAction(named: "Open Merged PRs on GitHub") { model.openOnGitHub(name) }
        } else {
            line.padding(.horizontal, -4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.label) repos, \(r.count) merged")
        }
    }
}
