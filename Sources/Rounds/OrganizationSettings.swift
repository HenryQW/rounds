import AppKit
import Foundation
import Observation
import RoundsCore
import RoundsUI
import SwiftUI

/// Local organization rules. The store refuses corrupt data and reloads before every change.
@MainActor @Observable
final class OrganizationSettingsState {
    static let shared = OrganizationSettingsState()
    private static let addedKey = "organizationAddedDirectories"
    private let directory: URL
    private(set) var policy = OrganizationPolicy()
    private(set) var loaded = false
    @ObservationIgnored private var lease: OrganizationPolicyLease?
    @ObservationIgnored private var leaseAttempted = false
    var hasLease: Bool { lease != nil }
    var mayRetry: Bool { lease != nil || !leaseAttempted }
    private(set) var needsRecovery = false
    var error: String?
    var warning: String?
    var addingOrganization = false
    var organizationName = ""
    var permissionOrganization: OrganizationPolicy.Organization?
    var confirmRecovery = false
    var permissionDestination: OrganizationDestination?
    var confirmPermission = false
    private(set) var addedDirectories: [String] = appDefaults.stringArray(forKey: addedKey) ?? []
    var store: OrganizationPolicyStore { OrganizationPolicyStore(url: directory.appending(path: "organization-policy.json")) }

    /// Tests give a folder of their own.
    init(directory: URL = Demo.isOn
        ? FileManager.default.temporaryDirectory.appending(path: "rounds-demo-\(UUID())")
        : URL.applicationSupportDirectory.appending(path: "Rounds")) {
        self.directory = directory
        reload()
        // Two fictional organizations with projects for the Organizations demo, in the demo's temporary folder.
        if Demo.isOn && loaded && policy.organizations.isEmpty {
            let folders = ["atlas", "harbor", "sketchbook", "notes"].map { directory.appending(path: $0) }
            for folder in folders { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            change {
                let labs = try $0.addOrganization(name: "Example Labs"), studio = try $0.addOrganization(name: "Example Studio")
                for (folder, id) in zip(folders, [labs, labs, studio]) { try $0.addRule(organizationID: id, match: .directory(folder.path)) }
            }
            addedDirectories = [folders[3].path]
        }
    }

    func reload() {
        do {
            if lease == nil {
                guard !leaseAttempted else { throw OrganizationPolicyError.anotherInstance }
                leaseAttempted = true
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                lease = try store.acquireLease()
            }
            policy = try store.load()
            loaded = true
            needsRecovery = false
            error = nil
        } catch {
            loaded = false
            needsRecovery = (error as? OrganizationPolicyError) == .interruptedWrite
            if (error as? OrganizationPolicyError) == .anotherInstance {
                self.error = "Another Rounds instance manages organization permissions. Quit this instance and reopen it after the other one closes."
            } else if lease == nil && leaseAttempted {
                self.error = "Could not acquire organization permissions. Quit Rounds and reopen it after resolving the error: \(error.localizedDescription)"
            } else {
                self.error = needsRecovery
                    ? "A rules update was interrupted. Remote sends remain blocked until you recover the rules."
                    : "Could not read organization rules: \(error.localizedDescription)"
            }
        }
    }

    func retry() {
        reload()
        if loaded { TicketStore.shared.checkGitHub() }
    }

    /// The broken folders at the last `checkFolders`, so that an open page follows a drive that goes or comes back.
    private(set) var brokenFolders: [String] = []

    func checkFolders() {
        let broken = policy.brokenDirectories
        if broken != brokenFolders { brokenFolders = broken }
    }

    /// Names the folders whose rule no longer holds; nil when each rule holds. Read from the disk at each call.
    var brokenRules: String? {
        _ = brokenFolders
        let folders = policy.brokenDirectories
        guard !folders.isEmpty else { return nil }
        return "All projects stay local, because \(folders.count == 1 ? "this folder is" : "these folders are") gone or replaced: "
            + folders.joined(separator: ", ") + ". If the folder is there, choose Move in Organizations, then its organization, or Keep Local if that fails. If its drive is off, connect the drive. If the folder is gone for good, choose Move, then Keep Local."
    }

    /// An organization with a project lets this service send. A session in no organization sends nothing (`PushStore.check`),
    /// so a folder whose rule does not put it in its organization is no project: a worktree that stays local.
    func allows(_ channel: PushChannel, destinations: [OrganizationDestination]) -> Bool {
        policy.organizations.contains { organization in
            // The permission first: it costs less than the folders.
            OrganizationSends(policy, organization.id, destinations: destinations).services.contains(.init(name: channel.title, allowed: true))
                && policy.rules.contains { rule in
                    guard rule.organizationID == organization.id, case .directory(let folder) = rule.match else { return false }
                    return policy.classify(sessionDirectory: folder, gitRemote: .unknown) == .classified(organizationID: organization.id.uuidString)
                }
        }
    }

    func withPolicy<T>(_ body: (OrganizationPolicy) throws -> T) throws -> T {
        guard lease != nil else { throw OrganizationPolicyError.anotherInstance }
        return try store.withPolicy(body)
    }

    func addOrganization() {
        let name = organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        change { _ = try $0.addOrganization(name: name) }
        if error == nil { organizationName = ""; addingOrganization = false }
    }

    func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Projects"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.path
            if !addedDirectories.contains(path) { addedDirectories.append(path) }
        }
        appDefaults.set(addedDirectories, forKey: Self.addedKey)
    }

    /// Moving one folder changes its explicit rule. Conflicting inherited rules remain local.
    func assign(_ path: String, to organization: UUID?) {
        change { try $0.assignDirectory(path, to: organization) }
    }

    func setPermission(organization: UUID, destination: OrganizationDestination, allowed: Bool) {
        change { policy in
            let current = PushStore.shared.organizationDestinations + TicketStore.shared.organizationDestinations
            guard current.contains(destination) else { throw AssignmentError.destinationChanged }
            if allowed {
                try policy.grant(organizationID: organization, service: destination.service, destinationIdentity: destination.identity)
            } else {
                try policy.revoke(organizationID: organization, service: destination.service, destinationIdentity: destination.identity)
            }
        }
    }

    func recoverRules() {
        guard lease != nil else { return }
        do {
            let result = try store.recoverInterruptedWrite()
            reload()
            if result == .savedNeedsRecovery {
                error = "Rules were saved, but recovery is still required."
            } else if loaded {
                TicketStore.shared.checkGitHub()
            }
            warning = result == .savedMarkerNotDurable ? "Rules were saved, but recovery may be needed after a restart." : nil
        } catch {
            self.error = "Could not recover organization rules: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func resetPermissions(service: String) -> Bool {
        guard lease != nil else { return false }
        do {
            let current = try store.load()
            guard current.grants.contains(where: { $0.service == service }) else { return true }
            return change { $0.revokeAll(service: service) }
        } catch {
            loaded = false
            self.error = "Organization permissions could not be read."
            return false
        }
    }

    @discardableResult
    func reconcilePermissions(service: String, destinationIdentity: String) -> Bool {
        guard lease != nil else { return false }
        do {
            let current = try store.load()
            guard current.grants.contains(where: { $0.service == service && $0.destinationIdentity != destinationIdentity }) else { return true }
            return change { $0.retainGrants(service: service, destinationIdentity: destinationIdentity) }
        } catch {
            loaded = false
            self.error = "Organization permissions could not be read."
            return false
        }
    }

    @discardableResult
    private func change(_ edit: (inout OrganizationPolicy) throws -> Void) -> Bool {
        guard lease != nil else { return false }
        do {
            let result = try store.update(edit)
            if result == .savedNeedsRecovery {
                reload()
                error = "Rules were saved, but recovery is required before remote sends."
                return false
            }
            policy = try store.load()
            loaded = true
            error = nil
            warning = result == .savedMarkerNotDurable ? "Rules were saved, but recovery may be needed after a restart." : nil
            return true
        } catch {
            let message: String
            switch error as? OrganizationPolicyError {
            case .conflict: message = "This folder conflicts with another organization rule. Resolve the conflict first."
            case .inheritedRule: message = "This folder inherits a rule from a parent folder. Change the parent rule first."
            case .assignedChildren: message = "Move this folder's assigned child projects first."
            case .remoteRulesUnavailable: message = "Git remote rules cannot be checked here. Projects stay local until their remotes can be verified."
            case .repositoryStaysLocal: message = "This folder is in a Git worktree, and its repository stays local. Choose Keep Local for this folder, then move the repository."
            case .repositoryUnproven: message = "Rounds cannot check the Git repository of this folder, so the folder stays local."
            default: message = error.localizedDescription
            }
            reload()
            if !needsRecovery { self.error = message }
            return false
        }
    }

    private enum AssignmentError: LocalizedError {
        case destinationChanged
        var errorDescription: String? {
            switch self {
            case .destinationChanged: "The destination changed. Review it again before allowing access."
            }
        }
    }
}

/// What a card of the page says about its organization, from the check that each send makes.
struct OrganizationSends: Equatable {
    struct Service: Equatable {
        let name: String
        let allowed: Bool
    }

    let services: [Service]
    /// A rule is broken, so nothing is sent.
    let isBlocked: Bool
    /// With no rule, no session is in the organization. A rule on a worktree that stays local counts, because a
    /// repository of its own in that worktree can send.
    let hasRule: Bool

    init(_ policy: OrganizationPolicy, _ organization: UUID, destinations: [OrganizationDestination]) {
        isBlocked = !policy.brokenDirectories.isEmpty
        hasRule = policy.rules.contains { $0.organizationID == organization }
        let known = destinations.map { destination in
            Service(name: destination.title, allowed: policy.allowsTransmission(.classified(organizationID: organization.uuidString),
                                                                               service: destination.service, destinationIdentity: destination.identity))
        }
        // A destination that Rounds cannot name now (Keychain not read, GitHub offline) can come back, and its permission counts then.
        let other = Set(policy.grants.filter { $0.organizationID == organization }.map(\.service)).subtracting(destinations.map(\.service))
        services = known + other.sorted().map { Service(name: Self.names[$0] ?? $0, allowed: true) }
    }

    private static let names = ["push-telegram": "Telegram", "push-bark": "Bark", "ticket-linear": "Linear", "ticket-github": "GitHub"]

    var showsServices: Bool { !isBlocked && services.contains(where: \.allowed) }
    var sends: Bool { showsServices && hasRule }

    var line: String {
        if isBlocked { return "Blocked now: nothing leaves this Mac." }
        if !showsServices { return "No service is allowed: nothing leaves this Mac." }
        return hasRule ? "Sends session information to the allowed services." : "No project: nothing leaves this Mac."
    }
}

struct OrganizationSettingsView: View {
    let model: AppModel
    @Bindable private var state = OrganizationSettingsState.shared
    private let pushes = PushStore.shared, tickets = TicketStore.shared

    var body: some View {
        // The Linear key is not observed, and this changes with it.
        let _ = tickets.hasLinearKey
        // A worktree or a subfolder shows as its project: a rule on the main checkout covers its worktrees.
        // Gone and temporary folders do not show.
        OrganizationsPage(state: state, projects: model.organizationDirectories.compactMap(organizationProject),
                          destinations: pushes.organizationDestinations + tickets.organizationDestinations)
        .onAppear {
            pushes.prepareOrganizationDestinations()
            tickets.prepareOrganizationDestinations()
        }
        .alert("Recover organization rules?", isPresented: $state.confirmRecovery) {
            Button("Cancel", role: .cancel) {}
            Button("Recover Rules", role: .destructive) { state.recoverRules() }
        } message: {
            Text("Rounds will remove all remote permissions. Review and allow each destination again.")
        }
        .sheet(item: $state.permissionOrganization) { organization in
            OrganizationPermissionsView(organization: organization)
        }
        .onDisappear {
            state.confirmRecovery = false
            state.permissionOrganization = nil
        }
        .sheet(isPresented: $state.addingOrganization) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Add an Organization").font(.headline)
                TextField("Organization name", text: $state.organizationName)
                if let error = state.error { NoteLine(error, .failed) }
                HStack { Spacer(); Button("Cancel") { state.addingOrganization = false; state.organizationName = "" }; Button("Add") { state.addOrganization() }.keyboardShortcut(.defaultAction) }
            }
            .padding(20).frame(width: 360)
        }
    }
}

/// The Organizations page (spec 2.7.1): a card for each organization, with what it sends, and one for the projects that stay local.
struct OrganizationsPage: View {
    let state: OrganizationSettingsState
    /// The projects of the sessions.
    let projects: [String]
    let destinations: [OrganizationDestination]

    private var paths: [String] {
        let stored = state.policy.rules.compactMap { rule -> String? in
            if case .directory(let path) = rule.match { return path }
            return nil
        }
        return Array(Set(projects + state.addedDirectories + stored)).sorted()
    }

    var body: some View {
        SettingsPageForm(SettingsPage.organizations.title, SettingsPage.organizations.summary) {
            problems
            if state.loaded {
                let groups = state.policy.grouped(paths)
                // Not in the ForEach: it does not run again for a folder that is gone, because its organizations are the same.
                let allSends = Dictionary(uniqueKeysWithValues: state.policy.organizations.map { ($0.id, OrganizationSends(state.policy, $0.id, destinations: destinations)) })
                ForEach(state.policy.organizations) { item in
                    let sends = allSends[item.id]!
                    card(item.id, groups[item.id] ?? []) {
                        CardHeading(item.name, line: sends.line, mark: mark(sends: sends.sends)) {
                            Button("Permissions…") { state.permissionOrganization = item }.accessibilityLabel("Permissions for \(item.name)…")
                        }
                        if sends.showsServices { part(services(sends.services)) }
                    }
                }
                card(nil, groups[nil] ?? []) {
                    CardHeading("Keep local", line: "Nothing leaves this Mac: no ticket lookup, no remote alert.", mark: mark(sends: false)) {
                        Button("Add Project…") { state.addProject() }
                    }
                } notes: {
                    VStack(alignment: .leading, spacing: PageLayout.help) {
                        NoteLine("Drag a project to an organization, or use its menu. Its Git worktrees go with it or stay local.")
                        NoteLine("A project with no rule, or with rules that conflict, stays local. Moving a folder to Keep local also keeps its assigned child projects local.")
                    }
                }
                Section {
                    LabeledContent {
                        Button("Add Organization…") { state.addingOrganization = true }
                    } label: {
                        Text("Each organization has its own projects and permissions.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                state.checkFolders()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder private var problems: some View {
        let broken = state.brokenRules, canRetry = !state.loaded && !state.needsRecovery && state.mayRetry
        if state.error != nil || state.warning != nil || broken != nil || canRetry || state.needsRecovery {
            Section {
                if let error = state.error { NoteLine(error, .failed).textSelection(.enabled) }
                if let warning = state.warning { NoteLine(warning, .needsUser).textSelection(.enabled) }
                if let broken { NoteLine(broken, .needsUser).textSelection(.enabled) }
                if canRetry { Button("Retry") { state.retry() } }
                if state.needsRecovery { Button("Recover Rules…") { state.confirmRecovery = true } }
            }
        }
    }

    private func mark(sends: Bool) -> FilledMark {
        FilledMark(symbol: sends ? "paperplane.fill" : "lock.fill", base: sends ? .systemGreen : .systemGray, size: FilledMark.large)
    }

    /// One row of the form, so that a drop anywhere on the card counts.
    private func card(_ target: UUID?, _ items: [String], @ViewBuilder heading: () -> some View, @ViewBuilder notes: () -> some View = { EmptyView() }) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                heading()
                if items.isEmpty { part(Text("No project. Drop one here.").font(.callout).foregroundStyle(.secondary).padding(.leading, CardLayout.gutter)) }
                ForEach(items, id: \.self) { path in part(project(path)) }
            }
            .contentShape(.rect)
            .dropDestination(for: String.self) { items, _ in
                guard let path = items.first, paths.contains(path) else { return false }
                state.assign(path, to: target)
                return true
            }
        } footer: {
            notes()
        }
    }

    private func part(_ content: some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.vertical, PageLayout.listRow)
            content
        }
    }

    private func services(_ all: [OrganizationSends.Service]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.md) { serviceNames(all) }
            VStack(alignment: .leading, spacing: Space.xxs) { serviceNames(all) }
        }
        .font(.callout).padding(.leading, CardLayout.gutter)
    }

    private func serviceNames(_ all: [OrganizationSends.Service]) -> some View {
        ForEach(all, id: \.name) { service in
            HStack(spacing: 6) {
                Image(systemName: service.allowed ? "checkmark" : "lock.fill").font(.caption.weight(.semibold))
                    .foregroundStyle(service.allowed ? AnyShapeStyle(Color.stateText(.systemGreen)) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                Text(service.name).foregroundStyle(service.allowed ? .primary : .secondary)
                Text(service.allowed ? "allowed" : "not allowed").foregroundStyle(.secondary)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    private func project(_ path: String) -> some View {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return HStack(spacing: Space.sm) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).frame(width: FilledMark.large).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(path)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Menu("Move") {
                Button("Keep Local") { state.assign(path, to: nil) }
                ForEach(state.policy.organizations) { organization in
                    Button(organization.name) { state.assign(path, to: organization.id) }
                }
            }
            .fixedSize()
            .menuName("Move \(name)")
        }
        .contentShape(.rect)
        .draggable(path)
    }
}

private struct OrganizationPermissionsView: View {
    let organization: OrganizationPolicy.Organization
    @Environment(\.dismiss) private var dismiss
    @Bindable private var state = OrganizationSettingsState.shared
    @Bindable private var pushes = PushStore.shared
    @Bindable private var tickets = TicketStore.shared

    private var destinations: [OrganizationDestination] {
        pushes.organizationDestinations + tickets.organizationDestinations
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Permissions for \(organization.name)").font(.headline)
            Text("Allow each destination to receive information from this organization.")
                .foregroundStyle(.secondary)
            if let error = state.error { NoteLine(error, .failed) }
            if destinations.isEmpty {
                Text("No configured destinations are available. Add them in Notifications or Tickets.")
                    .foregroundStyle(.secondary)
            }
            ForEach(destinations) { destination in
                let allowed = state.policy.grants.contains {
                    $0.organizationID == organization.id && $0.service == destination.service && $0.destinationIdentity == destination.identity
                }
                HStack {
                    VStack(alignment: .leading) {
                        Text(destination.title)
                        Text(destination.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(allowed ? "Allowed" : "Not allowed").foregroundStyle(.secondary)
                    if allowed {
                        Button("Revoke") { state.setPermission(organization: organization.id, destination: destination, allowed: false) }
                    } else {
                        Button("Review…") {
                            state.permissionDestination = destination
                            state.confirmPermission = true
                        }
                    }
                }
                Divider()
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(minWidth: 440)
        .onAppear {
            pushes.prepareOrganizationDestinations()
            tickets.prepareOrganizationDestinations()
        }
        .onDisappear {
            state.confirmPermission = false
            state.permissionDestination = nil
        }
        .alert("Allow this destination?", isPresented: $state.confirmPermission, presenting: state.permissionDestination) { destination in
            Button("Cancel", role: .cancel) {}
            Button("Allow") { state.setPermission(organization: organization.id, destination: destination, allowed: true) }
        } message: { destination in
            Text("Allow \(destination.title) (\(destination.detail)) to receive information from \(organization.name). Alerts can include session titles and status. Ticket lookups can include branch names and issue links.")
        }
    }
}
