import Foundation

/// The approve function: approve teammates' PRs that pass the rules.
public struct ApproveSettings: Equatable, Sendable {
    public var enabled = true
    public var authors: [String] = []
    public var owners: [String] = []
    public var skipDrafts = true
    public var requireCIGreen = true
    public var approveWithoutChecks = false
    public var excludeBases: [String] = []
    /// A PR whose title or body has one of these, in any case, is never approved.
    public var skipKeywords: [String] = []
    /// A PR that changes a file matching one of these patterns (`PathGlob`) is never approved.
    public var skipPaths: [String] = []
    public var reviewBody = ""
    public init() {}
}

/// The merge function: merge the user's own PRs when every condition holds.
public struct MergeSettings: Equatable, Sendable {
    /// Off by default: the user turns it on in Settings.
    public var enabled = false
    /// Merges into staging and production branches still need the user, so they are never a default.
    public var bases = ["dev", "develop"]
    public var allowWithoutChecks = false
    public var requireLabel = ""
    /// Base to the label that a PR into it needs, besides `requireLabel`.
    public var requireLabelByBase: [String: String] = [:]
    /// Repo (owner/name) to merge, squash or rebase. Repos not listed use the repo's default method.
    public var method: [String: String] = [:]
    public var deleteBranch = false
    public init() {}

    /// Bases that need a warning in Settings.
    public static let protectedBases: Set<String> = ["staging", "master", "main", "production"]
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
    /// The `events` section; Settings does not show it.
    public var events = EventSettings()
    public init() {}
}

/// The `events` section: the command that House Rules runs for an event, and who gets each notice. An empty command
/// turns the events off.
public struct EventSettings: Equatable, Sendable {
    /// The program (an absolute path) and its arguments, with placeholders (`Events.arguments`); no shell.
    public var command: [String] = []
    public var routes: [EventRoute] = []

    /// The recipient of the first route that matches the PR; nil when no route matches.
    public func recipient(repo: String, base: String) -> String? {
        routes.first { $0.matches(repo: repo, base: base) }?.recipient
    }
}

/// One route: `repo` is `owner/name` or `owner/*` (each repo of the owner), compared without case. A set `base` must
/// equal the PR's base.
public struct EventRoute: Equatable, Sendable {
    public var repo: String
    public var base: String?
    public var recipient: String

    func matches(repo r: String, base b: String) -> Bool {
        let owner = repo.dropLast(2)
        let repoMatches = repo.hasSuffix("/*") ? r.lowercased().hasPrefix(owner.lowercased() + "/")
            : repo.caseInsensitiveCompare(r) == .orderedSame
        return repoMatches && (base == nil || base == b)
    }
}

public enum ConfigError: LocalizedError, Equatable {
    case notAnObject
    case wrongType(String)
    case empty
    case invalidLogin(String)
    case invalidBranch(String)
    case invalidTeamKey(String)
    case invalidWorkspace(String)
    case invalidInterval(Int)
    case notANumber(String)
    case duplicate(String)
    case invalidEvents(String)
    case invalidBaseLabel(String)
    case baseLabelWithoutBase(String)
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
        case .invalidTeamKey(let s): "\"\(s)\" is not a valid Linear team key. Use 2 to 10 letters or digits, starting with a letter."
        case .invalidWorkspace(let s): "\"\(s)\" is not a valid Linear workspace. Use lower-case letters, digits and hyphens."
        case .invalidInterval(let n): "\(n) minutes is not a valid interval. Use 1 to 1440."
        case .notANumber(let s): "\"\(s)\" is not a number of minutes. Use 1 to 1440."
        case .duplicate(let s): "\"\(s)\" is already in the list."
        case .invalidEvents(let s): s
        case .invalidBaseLabel(let s): s
        case .baseLabelWithoutBase(let b): "Clear the label of \(b) first."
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
/// a save writes the sectioned format.
public struct ConfigDocument {
    public private(set) var raw: [String: Any]
    public private(set) var fields: ConfigFields

    static let approveKeys = ["authors", "owners", "skip_drafts", "require_ci_green", "approve_without_checks",
                              "exclude_bases", "skip_keywords", "skip_paths", "review_body"]

    /// The defaults key that holds the rules: a dictionary with the keys of the old config.json.
    public static let defaultsKey = "houseRules"
    /// Set when the import ran or found no file, so a later delete of `houseRules` gives empty rules, not the old file.
    public static let importedKey = "houseRulesImported"

    public var isFlat: Bool { raw["approve"] == nil }

    public init(data: Data) throws {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ConfigError.notAnObject }
        try self.init(dictionary: raw)
    }

    public init(dictionary raw: [String: Any]) throws {
        self.raw = raw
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
        try a("owners") { f.approve.owners = $0 }
        try a("skip_drafts") { f.approve.skipDrafts = $0 }
        try a("require_ci_green") { f.approve.requireCIGreen = $0 }
        try a("approve_without_checks") { f.approve.approveWithoutChecks = $0 }
        try a("exclude_bases") { f.approve.excludeBases = $0 }
        try a("skip_keywords") { f.approve.skipKeywords = $0 }
        try a("skip_paths") { f.approve.skipPaths = $0 }
        try a("review_body") { f.approve.reviewBody = $0 }
        if let m = raw["merge"] {
            guard let d = m as? [String: Any] else { throw ConfigError.wrongType("merge") }
            let r = Reader(dict: d, prefix: "merge.")
            try r("enabled") { f.merge.enabled = $0 }
            try r("bases") { f.merge.bases = $0 }
            try r("allow_without_checks") { f.merge.allowWithoutChecks = $0 }
            try r("require_label") { f.merge.requireLabel = $0 }
            try r("method") { f.merge.method = $0 }
            try r("delete_branch") { f.merge.deleteBranch = $0 }
            var byBase: [String: String] = [:]
            try r("require_label_by_base") { byBase = $0 }
            f.merge.requireLabelByBase = try Self.labelsByBase(byBase)
            do {
                try Validation.checkLabelsByBase(f.merge)
            } catch ConfigError.baseLabelWithoutBase(let base) {
                throw ConfigError.invalidBaseLabel("merge.require_label_by_base[\"\(base)\"] is not one of merge.bases.")
            }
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

    static func labelsByBase(_ d: [String: String]) throws -> [String: String] {
        var out: [String: String] = [:]
        for (base, label) in d.sorted(by: { $0.key < $1.key }) {
            let b = base.trimmingCharacters(in: .whitespacesAndNewlines)
            let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "merge.require_label_by_base[\"\(base)\"]"
            guard Validation.isValidBranch(b) else { throw ConfigError.invalidBaseLabel("\(key) has \"\(base)\", which is not a valid branch name.") }
            guard !l.isEmpty else { throw ConfigError.invalidBaseLabel("\(key) is empty.") }
            out[b] = l
        }
        return out
    }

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
            let parts = route.repo.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, Validation.isValidLogin(String(parts[0])),
                  parts[1] == "*" || parts[1].wholeMatch(of: /[A-Za-z0-9._-]+/) != nil else {
                throw ConfigError.invalidEvents("events.routes[\(i)].repo \"\(route.repo)\" is not owner/name or owner/*.")
            }
            guard !route.recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ConfigError.invalidEvents("events.routes[\(i)].recipient is empty.")
            }
            e.routes.append(route)
        }
        if let program = e.command.first, !program.hasPrefix("/") {
            throw ConfigError.invalidEvents("events.command starts with \"\(program)\"; the first item must be the absolute path of a program.")
        }
        return e
    }

    /// Validates `fields` and returns the dictionary to store, sectioned, with every unknown key kept.
    public func dictionary(with fields: ConfigFields) throws -> [String: Any] {
        let f = try Validation.validate(fields)
        var out = raw
        var approve = (raw["approve"] as? [String: Any]) ?? [:]
        if isFlat { for k in Self.approveKeys { out[k] = nil } }
        approve["enabled"] = f.approve.enabled
        approve["authors"] = f.approve.authors
        approve["owners"] = f.approve.owners
        approve["skip_drafts"] = f.approve.skipDrafts
        approve["require_ci_green"] = f.approve.requireCIGreen
        approve["approve_without_checks"] = f.approve.approveWithoutChecks
        approve["exclude_bases"] = f.approve.excludeBases
        approve["skip_keywords"] = f.approve.skipKeywords
        approve["skip_paths"] = f.approve.skipPaths
        approve["review_body"] = f.approve.reviewBody
        out["approve"] = approve
        var merge = (raw["merge"] as? [String: Any]) ?? [:]
        merge["enabled"] = f.merge.enabled
        merge["bases"] = f.merge.bases
        merge["allow_without_checks"] = f.merge.allowWithoutChecks
        merge["require_label"] = f.merge.requireLabel
        merge["require_label_by_base"] = f.merge.requireLabelByBase.isEmpty ? nil : f.merge.requireLabelByBase
        merge["method"] = f.merge.method
        merge["delete_branch"] = f.merge.deleteBranch
        out["merge"] = merge
        out["interval_minutes"] = f.intervalMinutes
        out["linear_workspace"] = f.linearWorkspace
        out["linear_team_keys"] = f.linearTeamKeys
        return out
    }

    /// Reads the rules from `defaults`. With no value there, it imports `file` one time, as is. A missing file reads as
    /// the defaults, so a new install works before its first save. A file that cannot be read is not marked as imported.
    public static func load(from defaults: UserDefaults, importing file: URL) throws -> ConfigDocument {
        if let value = defaults.object(forKey: defaultsKey) {
            do {
                guard let d = value as? [String: Any] else { throw ConfigError.wrongType(defaultsKey) }
                return try ConfigDocument(dictionary: d)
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

    /// A key that is not a merge base would drop the rule without a word, so a typo or another case could merge
    /// into that base with no label.
    public static func checkLabelsByBase(_ m: MergeSettings) throws {
        if let base = m.requireLabelByBase.keys.sorted().first(where: { !m.bases.contains($0) }) {
            throw ConfigError.baseLabelWithoutBase(base)
        }
    }

    /// The labels after the user types `input` as the label of `base`: trimmed; empty removes the base.
    public static func set(label input: String, forBase base: String, in map: [String: String]) -> [String: String] {
        var m = map
        let label = input.trimmingCharacters(in: .whitespacesAndNewlines)
        m[base] = label.isEmpty ? nil : label
        return m
    }

    /// Trims and checks every list again, because the settings can hold values that the app did not add.
    public static func validate(_ fields: ConfigFields) throws -> ConfigFields {
        var f = fields
        f.approve.authors = try f.approve.authors.reduce([]) { try add(login: $1, to: $0) }
        f.approve.owners = try f.approve.owners.reduce([]) { try add(login: $1, to: $0) }
        f.approve.excludeBases = try f.approve.excludeBases.reduce([]) { try add(branch: $1, to: $0) }
        f.approve.skipKeywords = try f.approve.skipKeywords.reduce([]) { try add(keyword: $1, to: $0) }
        f.approve.skipPaths = try f.approve.skipPaths.reduce([]) { try add(path: $1, to: $0) }
        f.merge.bases = try f.merge.bases.reduce([]) { try add(branch: $1, to: $0) }
        f.merge.requireLabel = f.merge.requireLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        f.merge.requireLabelByBase = try ConfigDocument.labelsByBase(f.merge.requireLabelByBase)
        try checkLabelsByBase(f.merge)
        f.linearTeamKeys = try f.linearTeamKeys.reduce([]) { try add(teamKey: $1, to: $0) }
        f.linearWorkspace = f.linearWorkspace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard f.linearWorkspace.isEmpty || f.linearWorkspace.wholeMatch(of: /[a-z0-9][a-z0-9-]*/) != nil else { throw ConfigError.invalidWorkspace(f.linearWorkspace) }
        guard (1...1440).contains(f.intervalMinutes) else { throw ConfigError.invalidInterval(f.intervalMinutes) }
        return f
    }
}
