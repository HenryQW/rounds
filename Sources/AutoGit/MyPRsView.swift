import AppKit
import Observation
import AutoGitCore
import SwiftUI

@MainActor @Observable
final class PRsModel {
    // Each of these can change the pull requests that need the user, which Rounds lists in Last Call (D51).
    var prs: [PullRequest] = [] { didSet { AutoGitAttention.noteChange() } }
    var updated: Date? { didSet { AutoGitAttention.noteChange() } }
    var error: String? { didSet { AutoGitAttention.noteChange() } }
    var loading = false
    var config = ConfigFields() { didSet { AutoGitAttention.noteChange() } }
    var github: GitHubState? { didSet { AutoGitAttention.noteChange() } }
    /// The row actions that run now, by PR: "Merging…", "Closing…", "Rerunning…" or "Updating…" (NTF-2).
    var busy: [URL: String] = [:]
    /// The bodies of the open PRs, so a fetch asks only for new or edited ones (D19).
    @ObservationIgnored private(set) var bodies: GitHubData.Bodies = [:]
    /// The end of the last fetch, from a refresh or a pass, whether it worked or not.
    @ObservationIgnored private(set) var fetched: Date?
    @ObservationIgnored private let store: SharedStore

    /// Shows the open PRs of the record at once, so the window is never empty while the first refresh runs. The saved
    /// rules come with them: a PR needs the user for the same reasons before and after the first refresh (ATT-2).
    init(store: SharedStore) {
        self.store = store
        config = loadConfig().0
        do {
            let s = try store.get()
            prs = try s.openPRs()
            updated = try s.lastPRSave()
        } catch {
            self.error = "Cannot read the record: \(error.localizedDescription)"
        }
    }

    /// The count of open PRs; nil while the PRs are not known, so nothing shows a false zero.
    var openCount: Int? { cannotLoad || updated == nil ? nil : prs.count }

    var cannotLoad: Bool { error != nil || (github.map { !$0.isSignedIn } ?? false) }

    /// A fetch without the approve search; reads only.
    func refresh(olderThan seconds: TimeInterval = 0) async {
        guard !loading else { return }
        let (c, _) = loadConfig()
        // A saved setting changes the sections and the Linear keys, so it needs a fetch at once.
        if c == config, let fetched, Date().timeIntervalSince(fetched) < seconds { return }
        loading = true
        defer { loading = false }
        apply(await GitHub.fetch(config: c, withApprove: false, bodies: bodies), config: c)
    }

    /// A PR with failing CI, which the row menu can rerun (PRS-6).
    func failingPR(_ row: PRRow) -> PullRequest? {
        prs.first { $0.url == row.url && $0.ci == .failing }
    }

    /// One of the user's open PRs, which the row can merge or close (PRS-8).
    func ownPR(_ row: PRRow) -> PullRequest? {
        prs.first { $0.url == row.url }
    }

    /// A PR that is behind its base, whose branch the row menu can update (PRS-7).
    func behindPR(_ row: PRRow) -> PullRequest? {
        prs.first { $0.url == row.url && $0.mergeStateStatus == "BEHIND" }
    }

    /// Rerun Failed Jobs, then a refresh, so the CI mark shows the new runs.
    func rerunFailedJobs(_ pr: PullRequest) async {
        await writeThenRefresh(pr, "Rerunning…", "Could Not Rerun Failed Jobs") { await GitHub.rerunFailedJobs(pr) }
    }

    /// Update Branch, then a refresh, so the row shows the new merge state.
    func updateBranch(_ pr: PullRequest) async {
        await writeThenRefresh(pr, "Updating…", "Could Not Update the Branch") { await GitHub.updateBranch(pr) }
    }

    /// A write to GitHub, then a refresh after 5 s: GitHub starts the jobs or the checks a few seconds after the request.
    /// The row shows `progress` until the write ends. A failure shows an alert with the gh message (GEN-3).
    private func writeThenRefresh(_ pr: PullRequest, _ progress: String, _ failure: String, _ write: () async -> String?) async {
        busy[pr.url] = progress
        let error = await write()
        busy[pr.url] = nil
        if let error {
            showAlert(failure, error)
            return
        }
        try? await Task.sleep(for: .seconds(5))
        await refresh()
    }

    /// The last merge state that is not UNKNOWN of each open PR, so a notice does not report a conflict again (NTF-1).
    @ObservationIgnored private(set) var knownMergeStates: [URL: String] = [:]

    /// The open PRs as a notice compares them: with their last known merge state.
    var noticeBase: [PullRequest] { Notice.steady(prs, known: knownMergeStates) }

    /// The details of the PRs whose rows opened (PRS-9).
    private(set) var details = PRDetailsCache()

    /// Fetches a PR's details when its row opens: not while a fetch runs, and not when the details of its head commit
    /// are less than 60 s old.
    func loadDetails(_ pr: PullRequest) {
        guard details.needsFetch(pr.url, head: pr.headOid, now: Date()) else { return }
        details.set(.loading, pr.url, head: pr.headOid)
        // The model owns the fetch, so closing the row does not cancel the gh call halfway; the result is kept only
        // while the entry still waits for this head commit.
        Task {
            let result = await GitHub.details(pr)
            guard case .loading? = details.entry(pr.url, head: pr.headOid) else { return }
            switch result {
            case .success(let d): details.set(.loaded(d, at: Date()), pr.url, head: pr.headOid)
            case .failure(let e): details.set(.failed(e.text), pr.url, head: pr.headOid)
            }
        }
    }

    /// The sections with the progress of each busy row (NTF-2).
    func withProgress(_ sections: [PRSection]) -> [PRSection] {
        guard !busy.isEmpty else { return sections }
        return sections.map { s in
            var s = s
            s.rows = s.rows.map { r in
                var r = r
                r.progress = r.url.flatMap { busy[$0] }
                return r
            }
            return s
        }
    }

    /// Takes the result of a fetch: from a refresh, or from a pass, which asks for the same PRs. A refresh posts its
    /// notice here; a pass posts one notice with its actions (NTF-1).
    func apply(_ f: GitHub.Fetch, config c: ConfigFields, notify: Bool = true) {
        config = c
        fetched = Date()
        if let state = f.state { github = state }
        if let snap = f.snapshot {
            let now = Date()
            if notify { Notifier.post(Notice.summary(before: noticeBase, after: snap.prs)) }
            knownMergeStates = Notice.known(snap.prs, previous: knownMergeStates)
            prs = snap.prs
            bodies = snap.bodies
            updated = now
            error = loadConfig().1
            store.write { try $0.savePRs(snap.prs, at: now) }
        } else if let e = f.error {
            error = e
        }
    }
}

/// My PRs: Needs you, Ready to merge, Waiting on others and Drafts (PRS-1). The toolbar has Refresh and the GitHub account (GH-1).
struct MyPRsPage: View {
    @Bindable var model: PRsModel
    let list: PRListState
    /// A merge or close that the user confirmed (PRS-8); the app model runs and records it.
    let manual: (Pass.Action) async -> Void

    var body: some View {
        // A gh problem (GH-2) takes the place of the list, also over the PRs of the last save.
        let problem = model.github.flatMap { $0.isSignedIn ? nil : $0 }
        PRListView(title: "My PRs", subtitle: model.updated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? "",
                   sections: problem == nil ? model.withProgress(PRList.myPRs(model.prs, config: model.config)) : [], state: list,
                   commands: commands, details: { AnyView(PRDetailsView(row: $0, model: model, state: list)) }) {
            if let problem {
                GitHubProblemView(state: problem)
            } else if model.updated == nil && model.error == nil {
                ProgressView()
            } else {
                ContentUnavailableView("No Open PRs", systemImage: "arrow.triangle.pull")
            }
        }
        .toolbar {
            if model.loading {
                ToolbarItem(placement: .primaryAction) { ProgressView().controlSize(.small) }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(model.loading)
                    .help("Load the PRs again (⌘R)")
            }
            if let user = model.github?.user {
                ToolbarItem(placement: .primaryAction) { AccountBadge(user: user) }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = model.error { ErrorLine(text: error) }
        }
        // After a failed fetch, opening the page tries again at once.
        .onAppear { Task { await model.refresh(olderThan: model.cannotLoad ? 0 : 60) } }
    }

    /// The row's own commands: Rerun Failed Jobs (PRS-6) and Update Branch (PRS-7), in the row menu and as inline buttons.
    private func commands(_ row: PRRow) -> [RowCommand] {
        // A row whose action runs has no command until it ends (NTF-2), so the user cannot start it twice.
        guard let pr = model.ownPR(row), model.busy[pr.url] == nil else { return [] }
        // Every row has the same four slots in the same order; a command that does not apply leaves its slot empty.
        let failing = model.failingPR(row) != nil, behind = model.behindPR(row) != nil
        // GitHub would merge it now; the Auto Merge rules (bases, label) do not limit a merge that the user asks for.
        let args = !pr.isDraft && pr.mergeStateStatus == "CLEAN" ? MergeRules.ghArguments(pr, settings: model.config.merge) : nil
        let how = MergeRules.methodName(pr, settings: model.config.merge) + (model.config.merge.deleteBranch ? ", then deletes the branch" : "")
        return [
            RowCommand(title: "Rerun Failed Jobs", symbol: "arrow.triangle.2.circlepath", shortcut: KeyboardShortcut("r", modifiers: [.command, .shift]),
                       available: failing) { Task { await model.rerunFailedJobs(pr) } },
            RowCommand(title: "Update Branch", symbol: "arrow.triangle.branch", available: behind) { Task { await model.updateBranch(pr) } },
            RowCommand(title: "Merge…", symbol: "arrow.triangle.merge", available: args != nil) {
                guard let args, confirm("Merge \(pr.repo) #\(pr.number) into \(pr.base)?", "\(pr.title)\n\nHouse Rules merges it with \(how).",
                                        button: "Merge") else { return }
                Task { await manual(.merge(pr, arguments: args)) }
            },
            RowCommand(title: "Close…", symbol: "xmark.circle") {
                guard confirm("Close \(pr.repo) #\(pr.number)?", "\(pr.title)\n\nThe branch stays, so you can open the PR again on GitHub.",
                              button: "Close PR") else { return }
                Task { await manual(.close(pr)) }
            },
        ]
    }


    /// A confirmation with a text button that names the action; Cancel is the Escape key.
    private func confirm(_ title: String, _ text: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// An error over a list: a red mark and selectable text (GEN-3).
struct ErrorLine: View {
    let text: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Error")
                Text(text).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
        }
    }
}

extension GitHubState {
    var isSignedIn: Bool { user != nil }
    var user: GitHubUser? { if case .signedIn(let user) = self { user } else { nil } }

    /// One warning line for the status row; nil when signed in.
    var statusWarning: String? {
        switch self {
        case .signedIn: nil
        case .notInstalled: "GitHub CLI not found"
        case .notSignedIn: "Not signed in to GitHub CLI"
        case .failed: "GitHub CLI error"
        }
    }
}

/// The signed-in account: a small round avatar and the login.
struct AccountBadge: View {
    let user: GitHubUser

    var body: some View {
        HStack(spacing: 6) {
            AsyncImage(url: user.avatarURL) { phase in
                if let image = phase.image {
                    image.resizable()
                } else {
                    Text(user.login.prefix(1).uppercased())
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary)
                }
            }
            .frame(width: 20, height: 20)
            .clipShape(.circle)
            .accessibilityHidden(true)
            Text(user.login).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .help("Signed in to GitHub CLI as \(user.login)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("GitHub account \(user.login)")
    }
}

/// The native empty state for a GitHub CLI that is missing, signed out or failing.
struct GitHubProblemView: View {
    let state: GitHubState

    var body: some View {
        switch state {
        case .notInstalled:
            problem("GitHub CLI not found", "terminal", "Install it with:", GitHubState.installCommand)
        case .notSignedIn:
            problem("Not signed in to GitHub CLI", "person.crop.circle.badge.exclamationmark", "Run:", GitHubState.loginCommand)
        case .failed(let text):
            ContentUnavailableView {
                Label("GitHub CLI Error", systemImage: "exclamationmark.triangle")
            } description: {
                Text(text).textSelection(.enabled)
            }
            .frame(maxHeight: .infinity)
        case .signedIn:
            EmptyView()
        }
    }

    private func problem(_ title: String, _ symbol: String, _ help: String, _ command: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(help)
        } actions: {
            HStack {
                Text(command).font(.body.monospaced()).textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .help("Copy the command")
            }
        }
        .frame(maxHeight: .infinity)
    }
}

