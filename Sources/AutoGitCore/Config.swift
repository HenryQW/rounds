import CoreFoundation
import Foundation
import os

private let configLog = Logger(subsystem: "com.henryqw.rounds", category: "house-rules")

/// The approve function: approve teammates' PRs that pass the rules.
public struct ApproveSettings: Equatable, Sendable {
    public var enabled = true
    public var authors: [String] = []
    /// Authors whose PRs go to the reviewer only when someone asks the user for a review (EVT-9). No effect with no reviewer.
    public var requestAuthors: [String] = []
    public var owners: [String] = []
    /// `owner/name` or `owner/*`; empty: every repository.
    public var repos: [String] = []
    public var skipDrafts = true
    public var requireCIGreen = true
    public var approveWithoutChecks = false
    public var excludeBases: [String] = []
    /// A PR whose title or body has one of these, in any case, is never approved.
    public var skipKeywords: [String] = []
    /// A PR that changes a file matching one of these patterns (`PathGlob`) is never approved.
    public var skipPaths: [String] = []
    public var reviewBody = ""
    /// The recipient (an Orca bot, "bot:<name>") that gets a review notice in place of each approval; empty: approve.
    public var reviewer = ""
    public init() {}

    /// The reviewer while no bot is picked: a recipient with no name. It is not empty, so no code reads it as "approve".
    public static let noBot = "bot:"
    public var needsBot: Bool { reviewer == Self.noBot }

    /// Whether a pass looks for review requests: the reviewer answers them, so without one the list has no effect.
    public var readsRequests: Bool { !reviewer.isEmpty && !requestAuthors.isEmpty }

    static func name(of reviewer: String) -> String { reviewer == noBot ? "a bot" : reviewer }

    /// Whether `repos` lets a PR of `repo` through: to the reviewer, or to the approval.
    public func allows(repo: String) -> Bool {
        repos.isEmpty || repos.contains { EventRoute.matches($0, repo: repo) }
    }

    /// Whether the lists still let a review notice through that waits: its search ran with the lists of its pass.
    func allows(_ p: EventPayload) -> Bool {
        func has(_ logins: [String], _ login: String) -> Bool { logins.contains { $0.caseInsensitiveCompare(login) == .orderedSame } }
        return allows(repo: p.repo) && !excludeBases.contains(p.base)
            && (has(authors, p.author ?? "") || (p.requestedAt != nil && has(requestAuthors, p.author ?? "")))
            && (owners.isEmpty || has(owners, String(p.repo.prefix { $0 != "/" })))
    }
}

/// One base branch that Auto Merge merges into, and the label that a PR into it needs besides `requireLabel`.
public struct MergeBranch: Equatable, Sendable {
    public var base: String
    /// Empty: no label.
    public var label: String
    public init(base: String, label: String = "") {
        self.base = base
        self.label = label
    }
}

/// The merge function: merge the user's own PRs when every condition holds.
public struct MergeSettings: Equatable, Sendable {
    /// Off by default: the user turns it on in Settings.
    public var enabled = false
    /// Merges into staging and production branches still need the user, so they are never a default.
    public var branches = [MergeBranch(base: "dev"), MergeBranch(base: "develop")]
    public var stagingPaused = false
    public var allowWithoutChecks = false
    public var requireLabel = ""
    /// Repo (owner/name) to merge, squash or rebase. Repos not listed use the repo's default method.
    public var method: [String: String] = [:]
    public var deleteBranch = false
    public init() {}

    /// The bases in list order. A set keeps the label of each base that stays and drops a removed base with its label.
    public var bases: [String] {
        get { branches.map(\.base) }
        set { branches = newValue.map { MergeBranch(base: $0, label: label(for: $0) ?? "") } }
    }

    /// The label that a PR into `base` needs; nil when it needs none.
    public func label(for base: String) -> String? {
        branches.first { $0.base == base }.map(\.label).flatMap { $0.isEmpty ? nil : $0 }
    }

    public var basesWithOwnLabel: [MergeBranch] { branches.filter { !$0.label.isEmpty && $0.label != requireLabel } }

    /// The label that the user types for `base`, trimmed; empty clears it.
    public mutating func setLabel(_ input: String, for base: String) {
        guard let i = branches.firstIndex(where: { $0.base == base }) else { return }
        branches[i].label = input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static let stagingBase = "staging"

    public var isStagingPaused: Bool { stagingPaused && bases.contains(Self.stagingBase) }

    /// Bases that need a warning in Settings.
    public static let protectedBases: Set<String> = [stagingBase, "master", "main", "production"]
}

/// Everything the app reads from the House Rules settings.
public struct ConfigFields: Equatable, Sendable {
    public var approve = ApproveSettings()
    public var merge = MergeSettings()
    public var intervalMinutes = 10
    /// The Linear workspace slug in issue links.
    public var linearWorkspace = LinearKeys.defaultWorkspace
    /// When not empty, only keys of these Linear teams count as links.
    public var linearTeamKeys: [String] = []
    /// The `events` section; the Workflow page of Settings edits its routes.
    public var events = EventSettings()
    public init() {}

    /// Who gets the notice `p` now; nil keeps it waiting.
    public func recipient(of p: EventPayload) -> String? {
        guard p.kind == .review else { return events.recipient(repo: p.repo, base: p.base, kind: p.kind) }
        return approve.enabled && !approve.reviewer.isEmpty && !approve.needsBot && approve.allows(p) ? approve.reviewer : nil
    }
}

/// The `events` section: the command that House Rules runs for an event, and who gets each notice. An empty command
/// turns the events off.
public struct EventSettings: Equatable, Sendable {
    /// The program (an absolute path) and its arguments, with placeholders (`Events.arguments`); no shell.
    public var command: [String] = []
    public var routes: [EventRoute] = []

    public init(command: [String] = [], routes: [EventRoute] = []) {
        self.command = command
        self.routes = routes
    }

    /// The first route that matches the PR, on or off; nil when no route matches.
    public func route(repo: String, base: String) -> EventRoute? {
        routes.first { $0.matches(repo: repo, base: base) }
    }

    /// Whether a PR can get to route `index`: no earlier route takes each PR of it. The repo and base of a route stand for
    /// a PR that only it names; no branch has the name "*".
    public func isReached(_ index: Int) -> Bool {
        let r = routes[index]
        return routes.firstIndex { $0.matches(repo: r.repo, base: r.base ?? "*") } == index
    }

    /// The recipient of a notice of `kind`: that of the first route that matches the PR, when the route is on and sends
    /// `kind`. An off route takes the PR too, so no later route gets it.
    public func recipient(repo: String, base: String, kind: EventKind) -> String? {
        guard let r = route(repo: repo, base: base), r.enabled, r.events.contains(kind) else { return nil }
        return r.recipient
    }
}

/// One route: `repo` is `owner/name` or `owner/*` (each repo of the owner), compared without case. A set `base` must
/// equal the PR's base.
public struct EventRoute: Equatable, Sendable {
    public var repo: String
    public var base: String?
    public var recipient: String
    /// Off: no notice for the PRs that the route matches.
    public var enabled = true
    public var events = EventKind.routable
    var other = OtherKeys()

    public init(repo: String, base: String? = nil, recipient: String, enabled: Bool = true,
                events: [EventKind] = EventKind.routable) {
        self.repo = repo
        self.base = base
        self.recipient = recipient
        self.enabled = enabled
        self.events = events
    }

    func matches(repo r: String, base b: String) -> Bool {
        Self.matches(repo, repo: r) && (base == nil || base == b)
    }

    /// Whether `pattern` (`owner/name` or `owner/*`) matches the repository `r`, without case.
    static func matches(_ pattern: String, repo r: String) -> Bool {
        pattern.hasSuffix("/*") ? r.lowercased().hasPrefix(pattern.dropLast(2).lowercased() + "/")
            : pattern.caseInsensitiveCompare(r) == .orderedSame
    }
}

/// The keys of a stored entry that the app does not know. They go with the entry through each edit, Undo and Redo, so a
/// save does not remove them.
struct OtherKeys: Equatable, @unchecked Sendable {
    /// Never changed after `init`.
    private let stored: NSDictionary

    init(_ keys: [String: Any] = [:]) { stored = keys as NSDictionary }

    var keys: [String: Any] { stored as? [String: Any] ?? [:] }

    static func == (a: OtherKeys, b: OtherKeys) -> Bool { a.stored.isEqual(b.stored) }
}

public enum ConfigError: LocalizedError, Equatable {
    case notAnObject
    case wrongType(String)
    case empty
    case invalidLogin(String)
    case invalidBranch(String)
    case invalidRepo(String)
    case invalidTeamKey(String)
    case invalidWorkspace(String)
    case invalidInterval(Int)
    case notANumber(String)
    case duplicate(String)
    case invalidEvents(String)
    case blankReviewer
    case notPropertyList
    /// The source (a file path or the settings) and the reason.
    case cannotRead(String, String)

    public var errorDescription: String? {
        switch self {
        case .notAnObject: "config.json does not contain a JSON object."
        case .wrongType(let key): "The value of \"\(key)\" has the wrong type."
        case .empty: "Type a value first."
        case .invalidLogin(let s): "\"\(s)\" is not a valid GitHub login. Use letters, digits and single hyphens, at most 39 characters, with no hyphen at the start or end."
        case .invalidBranch(let s): "\"\(s)\" is not a valid branch name."
        case .invalidRepo(let s): "\"\(s)\" is not owner/name or owner/*."
        case .invalidTeamKey(let s): "\"\(s)\" is not a valid Linear team key. Use 2 to 10 letters or digits, starting with a letter."
        case .invalidWorkspace(let s): "\"\(s)\" is not a valid Linear workspace. Use lower-case letters, digits and hyphens."
        case .invalidInterval(let n): "\(n) minutes is not a valid interval. Use 1 to 1440."
        case .notANumber(let s): "\"\(s)\" is not a number of minutes. Use 1 to 1440."
        case .duplicate(let s): "\"\(s)\" is already in the list."
        case .invalidEvents(let s): s
        case .blankReviewer: "approve.reviewer has only spaces. Use an Orca bot such as \"bot:Name\", or an empty text to approve."
        case .notPropertyList: "It has a value that the settings cannot store, such as null."
        case .cannotRead(let source, let reason): "Cannot read \(source): \(reason)"
        }
    }
}

/// Reads typed values from one JSON object; a missing key keeps the default.
private struct Reader {
    let dict: [String: Any]
    let prefix: String

    func callAsFunction<T>(_ key: String, _ apply: (T) -> Void) throws {
        guard let v = dict[key] else { return }
        guard let t = v as? T else { throw ConfigError.wrongType(prefix + key) }
        apply(t)
    }
}

/// The rules as read from the settings. Keeps keys the app does not know, so a save does not remove them.
/// A flat dictionary (the keys of the approve function at the top level, the old format) reads as the approve section;
/// a whole-settings save writes the sectioned format.
public struct ConfigDocument {
    public private(set) var raw: [String: Any]
    public private(set) var fields: ConfigFields
    /// True when `migrated(_:)` changed the merge bases of the stored value; `load` then stores `raw` one time.
    public let migrated: Bool

    static let approveKeys = ["authors", "request_authors", "owners", "repos", "skip_drafts", "require_ci_green", "approve_without_checks",
                              "exclude_bases", "skip_keywords", "skip_paths", "review_body", "reviewer"]

    /// The defaults key that holds the rules: a dictionary with the keys of the old config.json.
    public static let defaultsKey = "houseRules"
    /// Set when the import ran or found no file, so a later delete of `houseRules` gives empty rules, not the old file.
    public static let importedKey = "houseRulesImported"

    public var isFlat: Bool { raw["approve"] == nil }

    public init(data: Data) throws {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ConfigError.notAnObject }
        try self.init(dictionary: raw)
    }

    public init(dictionary stored: [String: Any]) throws {
        let new = try Self.migrated(stored)
        let raw = new ?? stored
        self.raw = raw
        migrated = new != nil
        var f = ConfigFields()
        let top = Reader(dict: raw, prefix: "")
        let approveDict: [String: Any]
        if let a = raw["approve"] {
            guard let d = a as? [String: Any] else { throw ConfigError.wrongType("approve") }
            approveDict = d
        } else {
            approveDict = raw
        }
        let a = Reader(dict: approveDict, prefix: raw["approve"] == nil ? "" : "approve.")
        try a("enabled") { f.approve.enabled = $0 }
        try a("authors") { f.approve.authors = $0 }
        try a("request_authors") { f.approve.requestAuthors = $0 }
        try a("owners") { f.approve.owners = $0 }
        try a("repos") { f.approve.repos = $0 }
        // An entry that can match nothing would skip PRs with no error.
        if let bad = f.approve.repos.first(where: { !Validation.isValidRepo($0) }) { throw ConfigError.invalidRepo(bad) }
        try a("skip_drafts") { f.approve.skipDrafts = $0 }
        try a("require_ci_green") { f.approve.requireCIGreen = $0 }
        try a("approve_without_checks") { f.approve.approveWithoutChecks = $0 }
        try a("exclude_bases") { f.approve.excludeBases = $0 }
        try a("skip_keywords") { f.approve.skipKeywords = $0 }
        try a("skip_paths") { f.approve.skipPaths = $0 }
        try a("review_body") { f.approve.reviewBody = $0 }
        try a("reviewer") { f.approve.reviewer = $0 }
        f.approve.reviewer = try Validation.reviewer(f.approve.reviewer)
        if let m = raw["merge"] {
            guard let d = m as? [String: Any] else { throw ConfigError.wrongType("merge") }
            let r = Reader(dict: d, prefix: "merge.")
            try r("enabled") { f.merge.enabled = $0 }
            if let b = try Self.branches(r) { f.merge.branches = b }
            f.merge.stagingPaused = try Self.stagingPause(in: d)
            try r("allow_without_checks") { f.merge.allowWithoutChecks = $0 }
            try r("require_label") { f.merge.requireLabel = $0 }
            try r("method") { f.merge.method = $0 }
            try r("delete_branch") { f.merge.deleteBranch = $0 }
        }
        try top("interval_minutes") { f.intervalMinutes = $0 }
        try top("linear_workspace") { f.linearWorkspace = $0 }
        try top("linear_team_keys") { f.linearTeamKeys = $0 }
        if let e = raw["events"] {
            guard let d = e as? [String: Any] else { throw ConfigError.wrongType("events") }
            f.events = try Self.events(d)
        }
        fields = f
    }

    private static func stagingPause(in merge: [String: Any]) throws -> Bool {
        guard let value = merge["staging_paused"] else { return false }
        guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
            throw ConfigError.wrongType("merge.staging_paused")
        }
        return flag.boolValue
    }

    /// The settings with the merge bases in their strictest form, or nil when they are already in it. The old
    /// `merge.bases` and `merge.require_label_by_base` (D57) go into `merge.branches` (D59). Bases compare trimmed and
    /// without case, and the entries of one base become one: a label on any of them is required, and two labels make
    /// the base merge nothing. A label of a base that is not merged is dropped. Each drop logs a warning. It does not
    /// validate, so settings that loaded before still load, and it never fails a pass for a rule it can make stricter.
    static func migrated(_ raw: [String: Any]) throws -> [String: Any]? {
        guard let merge = raw["merge"] as? [String: Any],
              merge["branches"] != nil || merge["bases"] != nil || merge["require_label_by_base"] != nil else { return nil }
        let r = Reader(dict: merge, prefix: "merge.")
        var entries: [MergeBranch] = MergeSettings().branches
        if let b = try branches(r) {
            entries = b
        } else {
            try r("bases") { (bases: [String]) in entries = bases.map { MergeBranch(base: $0) } }
        }
        var byBase: [String: String] = [:]
        try r("require_label_by_base") { byBase = $0 }
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var keys: [String] = []
        var names: [String: String] = [:]
        var labels: [String: Set<String>] = [:]
        for e in entries where !trim(e.base).isEmpty {
            let key = trim(e.base).lowercased()
            if names[key] == nil { keys.append(key); names[key] = trim(e.base) }
            if !trim(e.label).isEmpty { labels[key, default: []].insert(trim(e.label)) }
        }
        for (base, label) in byBase.sorted(by: { $0.key < $1.key }) where !trim(label).isEmpty {
            let key = trim(base).lowercased()
            if names[key] != nil {
                labels[key, default: []].insert(trim(label))
            } else {
                configLog.warning("House Rules dropped the label \(label, privacy: .public) of \(base, privacy: .public): Auto Merge does not merge into that base.")
            }
        }
        let branches = keys.compactMap { key -> MergeBranch? in
            let l = (labels[key] ?? []).sorted()
            guard l.count < 2 else {
                configLog.warning("House Rules does not merge into \(names[key]!, privacy: .public): it has the labels \(l.joined(separator: ", "), privacy: .public), and only one can be required.")
                return nil
            }
            return MergeBranch(base: names[key]!, label: l.first ?? "")
        }
        var out = merge
        out["bases"] = nil
        out["require_label_by_base"] = nil
        out["branches"] = branches.map(Self.dictionary)
        guard !(out as NSDictionary).isEqual(to: merge) else { return nil }
        var all = raw
        all["merge"] = out
        return all
    }

    /// `merge.branches` as stored, nil when absent.
    fileprivate static func branches(_ r: Reader) throws -> [MergeBranch]? {
        var list: [[String: Any]]?
        try r("branches") { list = $0 }
        return try list?.enumerated().map { i, d in
            let r = Reader(dict: d, prefix: "merge.branches[\(i)].")
            var b = MergeBranch(base: "")
            try r("base") { b.base = $0 }
            try r("label") { b.label = $0 }
            return b
        }
    }

    static func dictionary(_ b: MergeBranch) -> [String: String] {
        b.label.isEmpty ? ["base": b.base] : ["base": b.base, "label": b.label]
    }

    private static let routeKeys: Set = ["repo", "base", "recipient", "enabled", "events"]

    /// The `events` section, checked.
    static func events(_ d: [String: Any]) throws -> EventSettings {
        let r = Reader(dict: d, prefix: "events.")
        var e = EventSettings()
        try r("command") { e.command = $0 }
        var routes: [[String: Any]] = []
        try r("routes") { routes = $0 }
        for (i, dict) in routes.enumerated() {
            let r = Reader(dict: dict, prefix: "events.routes[\(i)].")
            var route = EventRoute(repo: "", recipient: "")
            try r("repo") { route.repo = $0 }
            try r("base") { (b: String) in route.base = b }
            try r("recipient") { route.recipient = $0 }
            try r("enabled") { route.enabled = $0 }
            var kinds: [String]?
            try r("events") { kinds = $0 }
            if let kinds {
                route.events = try kinds.map { k in
                    guard let kind = EventKind(rawValue: k), EventKind.routable.contains(kind) else {
                        throw ConfigError.invalidEvents("events.routes[\(i)].events has \"\(k)\"; use merged, blocked or merge_failed.")
                    }
                    return kind
                }
            }
            guard Validation.isValidRepo(route.repo) else {
                throw ConfigError.invalidEvents("events.routes[\(i)].repo \"\(route.repo)\" is not owner/name or owner/*.")
            }
            guard !route.recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ConfigError.invalidEvents("events.routes[\(i)].recipient is empty.")
            }
            route.other = OtherKeys(dict.filter { !routeKeys.contains($0.key) })
            e.routes.append(route)
        }
        if let program = e.command.first, !program.hasPrefix("/") {
            throw ConfigError.invalidEvents("events.command starts with \"\(program)\"; the first item must be the absolute path of a program.")
        }
        return e
    }

    /// Validates `fields` and returns the dictionary to store, sectioned, with every unknown key kept.
    public func dictionary(with fields: ConfigFields) throws -> [String: Any] {
        let f = try Validation.validate(fields, stored: self.fields)
        var out = raw
        var approve = (raw["approve"] as? [String: Any]) ?? [:]
        if isFlat { for k in Self.approveKeys { out[k] = nil } }
        approve["enabled"] = f.approve.enabled
        approve["authors"] = f.approve.authors
        approve["request_authors"] = f.approve.requestAuthors
        approve["owners"] = f.approve.owners
        approve["repos"] = f.approve.repos
        approve["skip_drafts"] = f.approve.skipDrafts
        approve["require_ci_green"] = f.approve.requireCIGreen
        approve["approve_without_checks"] = f.approve.approveWithoutChecks
        approve["exclude_bases"] = f.approve.excludeBases
        approve["skip_keywords"] = f.approve.skipKeywords
        approve["skip_paths"] = f.approve.skipPaths
        approve["review_body"] = f.approve.reviewBody
        approve["reviewer"] = f.approve.reviewer
        out["approve"] = approve
        var merge = (raw["merge"] as? [String: Any]) ?? [:]
        merge["enabled"] = f.merge.enabled
        merge["branches"] = f.merge.branches.map(Self.dictionary)
        merge["staging_paused"] = f.merge.stagingPaused
        merge["allow_without_checks"] = f.merge.allowWithoutChecks
        merge["require_label"] = f.merge.requireLabel
        merge["method"] = f.merge.method
        merge["delete_branch"] = f.merge.deleteBranch
        out["merge"] = merge
        out["interval_minutes"] = f.intervalMinutes
        out["linear_workspace"] = f.linearWorkspace
        out["linear_team_keys"] = f.linearTeamKeys
        var events = (raw["events"] as? [String: Any]) ?? [:]
        events["command"] = f.events.command.isEmpty ? nil : f.events.command
        events["routes"] = f.events.routes.isEmpty ? nil : f.events.routes.map(Self.dictionary)
        // The check of a read, so a save never writes events that do not load.
        _ = try Self.events(events)
        out["events"] = events.isEmpty ? nil : events
        return out
    }

    static func dictionary(_ r: EventRoute) -> [String: Any] {
        var d = r.other.keys
        (d["repo"], d["recipient"], d["enabled"], d["events"]) = (r.repo, r.recipient, r.enabled, r.events.map(\.rawValue))
        d["base"] = r.base
        return d
    }

    /// Reads the rules from `defaults`. With no value there, it imports `file` one time, as is. A missing file reads as
    /// the defaults, so a new install works before its first save. A file that cannot be read is not marked as imported.
    public static func load(from defaults: UserDefaults, importing file: URL) throws -> ConfigDocument {
        if let value = defaults.object(forKey: defaultsKey) {
            do {
                guard let d = value as? [String: Any] else { throw ConfigError.wrongType(defaultsKey) }
                let doc = try ConfigDocument(dictionary: d)
                if doc.migrated { defaults.set(doc.raw, forKey: defaultsKey) }
                return doc
            } catch {
                throw ConfigError.cannotRead("the House Rules settings", error.localizedDescription)
            }
        }
        if defaults.bool(forKey: importedKey) { return try ConfigDocument(dictionary: [:]) }
        var doc: ConfigDocument
        do {
            doc = try ConfigDocument(data: Data(contentsOf: file))
            // UserDefaults.set stops the app on a value that is not a property list, such as a JSON null.
            guard PropertyListSerialization.propertyList(doc.raw, isValidFor: .binary) else { throw ConfigError.notPropertyList }
        } catch CocoaError.fileReadNoSuchFile {
            doc = try ConfigDocument(dictionary: [:])
        } catch {
            throw ConfigError.cannotRead(file.path, error.localizedDescription)
        }
        defaults.set(doc.raw, forKey: defaultsKey)
        defaults.set(true, forKey: importedKey)
        return doc
    }

    /// Validates `fields`, writes them to `defaults` and returns the document as saved.
    @discardableResult
    public func save(_ fields: ConfigFields, to defaults: UserDefaults) throws -> ConfigDocument {
        let d = try dictionary(with: fields)
        defaults.set(d, forKey: Self.defaultsKey)
        return try ConfigDocument(dictionary: d)
    }

    package func saveStagingPause(_ paused: Bool, to defaults: UserDefaults) throws -> ConfigDocument {
        var updated = raw
        var merge = (raw["merge"] as? [String: Any]) ?? [:]
        merge["staging_paused"] = paused
        updated["merge"] = merge
        let document = try ConfigDocument(dictionary: updated)
        defaults.set(document.raw, forKey: Self.defaultsKey)
        return document
    }
}

public enum Validation {
    /// GitHub login: letters, digits and single hyphens, no hyphen at the ends, at most 39 characters.
    public static func isValidLogin(_ s: String) -> Bool {
        s.count <= 39 && s.wholeMatch(of: /[A-Za-z0-9](?:-?[A-Za-z0-9])*/) != nil
    }

    /// A branch name as git accepts it, roughly: no spaces, no control characters, none of `~^:?*[\`, no `..`.
    public static func isValidBranch(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix("-") && !s.hasSuffix("/") && !s.hasSuffix(".lock") && !s.contains("..")
            && s.rangeOfCharacter(from: CharacterSet(charactersIn: " ~^:?*[\\").union(.controlCharacters)) == nil
    }

    /// `owner/name`, or `owner/*` for each repository of the owner.
    static func isValidRepo(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && isValidLogin(String(parts[0]))
            && (parts[1] == "*" || parts[1].wholeMatch(of: /[A-Za-z0-9._-]+/) != nil)
    }

    /// Returns `list` with `input` added, trimmed. Logins compare without case, as GitHub does.
    public static func add(login input: String, to list: [String]) throws -> [String] {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ConfigError.empty }
        guard isValidLogin(s) else { throw ConfigError.invalidLogin(s) }
        guard !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    public static func add(branch input: String, to list: [String]) throws -> [String] {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ConfigError.empty }
        guard isValidBranch(s) else { throw ConfigError.invalidBranch(s) }
        guard !list.contains(s) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    /// Repositories compare without case, as GitHub does.
    public static func add(repo input: String, to list: [String]) throws -> [String] {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ConfigError.empty }
        guard isValidRepo(s) else { throw ConfigError.invalidRepo(s) }
        guard !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    /// Skip keywords are trimmed; they match in any case, so a duplicate is one in any case.
    public static func add(keyword input: String, to list: [String]) throws -> [String] {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ConfigError.empty }
        guard !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    /// Skip paths are trimmed, after an optional `!`. A leading `/` stays only where it changes the match: on a name
    /// with no other `/`, which without it matches in any folder (`PathGlob`). They match in any case.
    public static func add(path input: String, to list: [String]) throws -> [String] {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let not = s.hasPrefix("!")
        if not { s = s.dropFirst().trimmingCharacters(in: .whitespaces) }
        let rooted = s.hasPrefix("/")
        while s.hasPrefix("/") { s.removeFirst() }
        guard !s.isEmpty else { throw ConfigError.empty }
        if rooted && !s.contains("/") { s = "/" + s }
        if not { s = "!" + s }
        guard !list.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    /// The pass interval as the user typed it, trimmed. Out of range is an error, not a value moved into the range.
    public static func interval(_ input: String) throws -> Int {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(s) else { throw s.isEmpty ? ConfigError.empty : ConfigError.notANumber(s) }
        guard (1...1440).contains(n) else { throw ConfigError.invalidInterval(n) }
        return n
    }

    /// Linear team keys are stored upper case.
    public static func add(teamKey input: String, to list: [String]) throws -> [String] {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !s.isEmpty else { throw ConfigError.empty }
        guard s.wholeMatch(of: /[A-Z][A-Z0-9]{1,9}/) != nil else { throw ConfigError.invalidTeamKey(s) }
        guard !list.contains(s) else { throw ConfigError.duplicate(s) }
        return list + [s]
    }

    /// The reviewer trimmed. A blank one is an error, because an empty reviewer means "approve".
    static func reviewer(_ s: String) throws -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.isEmpty || !t.isEmpty else { throw ConfigError.blankReviewer }
        return t
    }

    /// Trims and checks every list again, because the settings can hold values that the app did not add. A change of
    /// `stored` that only removes entries of one list passes as it is: else two bad entries keep each other in.
    public static func validate(_ fields: ConfigFields, stored: ConfigFields? = nil) throws -> ConfigFields {
        if let stored, onlyRemoves(fields, from: stored) { return fields }
        var f = fields
        f.approve.authors = try f.approve.authors.reduce([]) { try add(login: $1, to: $0) }
        f.approve.requestAuthors = try f.approve.requestAuthors.reduce([]) { try add(login: $1, to: $0) }
        f.approve.owners = try f.approve.owners.reduce([]) { try add(login: $1, to: $0) }
        f.approve.repos = try f.approve.repos.reduce([]) { try add(repo: $1, to: $0) }
        f.approve.excludeBases = try f.approve.excludeBases.reduce([]) { try add(branch: $1, to: $0) }
        f.approve.skipKeywords = try f.approve.skipKeywords.reduce([]) { try add(keyword: $1, to: $0) }
        f.approve.skipPaths = try f.approve.skipPaths.reduce([]) { try add(path: $1, to: $0) }
        f.approve.reviewer = try reviewer(f.approve.reviewer)
        let bases = try f.merge.bases.reduce([]) { try add(branch: $1, to: $0) }
        f.merge.branches = zip(bases, f.merge.branches).map { MergeBranch(base: $0, label: $1.label.trimmingCharacters(in: .whitespacesAndNewlines)) }
        f.merge.requireLabel = f.merge.requireLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        f.linearTeamKeys = try f.linearTeamKeys.reduce([]) { try add(teamKey: $1, to: $0) }
        f.linearWorkspace = f.linearWorkspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard f.linearWorkspace.isEmpty || f.linearWorkspace.wholeMatch(of: /[a-z0-9][a-z0-9-]*/) != nil else { throw ConfigError.invalidWorkspace(f.linearWorkspace) }
        guard (1...1440).contains(f.intervalMinutes) else { throw ConfigError.invalidInterval(f.intervalMinutes) }
        return f
    }

    private static func onlyRemoves(_ new: ConfigFields, from old: ConfigFields) -> Bool {
        func removes<T: Equatable>(_ list: WritableKeyPath<ConfigFields, [T]>) -> Bool {
            var rest = new
            rest[keyPath: list] = old[keyPath: list]
            return rest == old && new[keyPath: list].count < old[keyPath: list].count && new[keyPath: list].allSatisfy(old[keyPath: list].contains)
        }
        return [\.approve.authors, \.approve.requestAuthors, \.approve.owners, \.approve.repos, \.approve.excludeBases, \.approve.skipKeywords,
                \.approve.skipPaths, \.linearTeamKeys].contains(where: removes) || removes(\.merge.branches) || removes(\.events.routes)
    }
}
