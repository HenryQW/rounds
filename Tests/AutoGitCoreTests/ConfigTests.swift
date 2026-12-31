import Foundation
import TestDefaults
import Testing
@testable import AutoGitCore

/// The shape of the user's flat config before sections (logins are placeholders).
private let flat = """
{
  "approve_without_checks" : true,
  "authors" : ["alice-x", "BobX", "carol-x", "dave-x"],
  "exclude_bases" : [],
  "owners" : ["Acme"],
  "require_ci_green" : true,
  "review_body" : "",
  "skip_drafts" : false,
  "linear_workspace" : "acme",
  "future_key" : {"a" : [1, 2]}
}
"""

private let sectioned = """
{"approve": {"enabled": false, "authors": ["alice"], "extra_in_section": 7},
 "merge": {"enabled": true, "bases": ["dev"], "require_label": "automerge", "method": {"o/r": "squash"}},
 "interval_minutes": 5, "future_key": true}
"""

/// Settings in memory and a config.json path in a temp folder of its own, so a test never touches the app's settings or the
/// user's file.
private func testSettings() throws -> (defaults: UserDefaults, file: URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (MemoryDefaults(), folder.appending(path: "config.json"))
}

private func remove(_ s: (defaults: UserDefaults, file: URL)) {
    try? FileManager.default.removeItem(at: s.file.deletingLastPathComponent())
}

private func withSettings(file text: String? = nil, _ body: (UserDefaults, URL) throws -> Void) throws {
    let s = try testSettings()
    defer { remove(s) }
    if let text { try Data(text.utf8).write(to: s.file) }
    try body(s.defaults, s.file)
}

private func stored(_ defaults: UserDefaults) -> [String: Any]? { defaults.dictionary(forKey: "houseRules") }

@Test func flatFileReadsAsApproveSectionWithDefaults() throws {
    let f = try ConfigDocument(data: Data(flat.utf8)).fields
    #expect(f.approve.enabled)
    #expect(f.approve.authors == ["alice-x", "BobX", "carol-x", "dave-x"])
    #expect(f.approve.approveWithoutChecks && !f.approve.skipDrafts && f.approve.reviewBody.isEmpty)
    #expect(f.merge == MergeSettings())
    #expect(f.merge.bases == ["dev", "develop"] && !f.merge.enabled && !f.merge.allowWithoutChecks && !f.merge.deleteBranch)
    #expect(f.linearWorkspace == "acme")
    #expect(f.intervalMinutes == 10)
}

@Test func migrationKeepsValuesAndUnknownKeys() throws { try withSettings(file: flat) { defaults, file in
    let doc = try ConfigDocument.load(from: defaults, importing: file)
    try doc.save(doc.fields, to: defaults)
    let raw = try #require(stored(defaults))
    #expect(raw["authors"] == nil && raw["skip_drafts"] == nil)
    #expect((raw["future_key"] as? [String: Any])?["a"] as? [Int] == [1, 2])
    let approve = try #require(raw["approve"] as? [String: Any])
    #expect(approve["approve_without_checks"] as? Bool == true)
    #expect(approve["skip_drafts"] as? Bool == false)
    #expect(approve["review_body"] as? String == "")
    #expect(approve["skip_keywords"] as? [String] == [])
    #expect(approve["skip_paths"] as? [String] == [])
    let back = try ConfigDocument.load(from: defaults, importing: file)
    #expect(!back.isFlat)
    #expect(back.fields == doc.fields)
} }

@Test func sectionedFileKeepsKeysInsideSections() throws { try withSettings(file: sectioned) { defaults, file in
    let doc = try ConfigDocument.load(from: defaults, importing: file)
    #expect(!doc.fields.approve.enabled && doc.fields.merge.enabled && doc.fields.intervalMinutes == 5)
    #expect(doc.fields.merge.method == ["o/r": "squash"])
    var f = doc.fields
    f.merge.bases.append("develop")
    try doc.save(f, to: defaults)
    let raw = try #require(stored(defaults))
    #expect((raw["approve"] as? [String: Any])?["extra_in_section"] as? Int == 7)
    #expect(raw["future_key"] as? Bool == true)
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields.merge.bases == ["dev", "develop"])
} }

@Test func wrongTypesAreErrors() {
    #expect(throws: ConfigError.wrongType("authors")) { try ConfigDocument(data: Data(#"{"authors": "alice"}"#.utf8)) }
    #expect(throws: ConfigError.wrongType("merge.bases")) { try ConfigDocument(data: Data(#"{"merge": {"bases": "dev"}}"#.utf8)) }
    #expect(throws: ConfigError.wrongType("merge.require_label_by_base")) {
        try ConfigDocument(data: Data(#"{"merge": {"require_label_by_base": ["staging"]}}"#.utf8))
    }
    #expect(throws: ConfigError.wrongType("merge.branches")) { try ConfigDocument(data: Data(#"{"merge": {"branches": ["dev"]}}"#.utf8)) }
    #expect(throws: ConfigError.wrongType("merge.branches[1].label")) {
        try ConfigDocument(data: Data(#"{"merge": {"branches": [{"base": "dev"}, {"base": "staging", "label": 1}]}}"#.utf8))
    }
    #expect(throws: ConfigError.notAnObject) { try ConfigDocument(data: Data("[1]".utf8)) }
}

private func branches(_ pairs: (String, String)...) -> [MergeBranch] { pairs.map { MergeBranch(base: $0.0, label: $0.1) } }

private let mergeSectionsToNormalize: [(oldMerge: String, expected: [MergeBranch])] = [
    (#"{"bases": ["dev", "develop"]}"#, branches(("dev", ""), ("develop", ""))),
    (#"{"bases": ["dev", "develop", "staging"], "require_label_by_base": {"staging": "merge-now"}}"#,
     branches(("dev", ""), ("develop", ""), ("staging", "merge-now"))),
    (#"{"require_label_by_base": {"develop": "go"}}"#, branches(("dev", ""), ("develop", "go"))),
    (#"{"bases": ["staging"], "require_label_by_base": {" staging ": " merge-now "}}"#, branches(("staging", "merge-now"))),
    (#"{"bases": [" staging "], "require_label_by_base": {"staging": "merge-now"}}"#, branches(("staging", "merge-now"))),
    (#"{"bases": ["dev"], "require_label_by_base": {"staging": "merge-now"}}"#, branches(("dev", ""))),
    (#"{"bases": ["dev", "staging"], "require_label_by_base": {"Staging": "merge-now"}}"#, branches(("dev", ""), ("staging", "merge-now"))),
    (#"{"bases": ["staging"], "require_label_by_base": {"staging": "a", "Staging": "b"}}"#, []),
    (#"{"branches": [{"base": "main"}], "bases": ["dev"], "require_label_by_base": {"dev": "x"}}"#, branches(("main", ""))),
    (#"{"branches": [{"base": "staging"}, {"base": "staging", "label": "merge-now"}]}"#, branches(("staging", "merge-now"))),
    (#"{"branches": [{"base": "dev"}, {"base": "staging"}], "require_label_by_base": {"staging": "merge-now"}}"#,
     branches(("dev", ""), ("staging", "merge-now"))),
    (#"{"branches": [{"base": "staging"}, {"base": "Staging"}], "require_label_by_base": {"STAGING": "merge-now"}}"#,
     branches(("staging", "merge-now"))),
    (#"{"branches": [{"base": "dev"}, {"base": "staging", "label": "a"}, {"base": "Staging", "label": "b"}]}"#, branches(("dev", ""))),
    (#"{"branches": [{"base": " dev ", "label": "  "}]}"#, branches(("dev", ""))),
]

private func checkMigrated(_ doc: ConfigDocument, _ expected: [MergeBranch], stored defaults: UserDefaults) throws {
    #expect(doc.fields.merge.branches == expected)
    let merge = try #require(stored(defaults)?["merge"] as? [String: Any])
    #expect(merge["bases"] == nil && merge["require_label_by_base"] == nil && merge["keep"] as? Int == 1)
    #expect(merge["branches"] as? [[String: String]] == expected.map { $0.label.isEmpty ? ["base": $0.base] : ["base": $0.base, "label": $0.label] })
}

@Test(arguments: mergeSectionsToNormalize)
func aMergeSectionTakesItsStrictestFormAndIsStoredOneTime(merge: String, expected: [MergeBranch]) throws {
    let text = #"{"merge": "# + String(merge.dropLast()) + #", "keep": 1}}"#
    try withSettings { defaults, file in
        defaults.set(try JSONSerialization.jsonObject(with: Data(text.utf8)), forKey: "houseRules")
        let doc = try ConfigDocument.load(from: defaults, importing: file)
        #expect(doc.migrated)
        try checkMigrated(doc, expected, stored: defaults)
        let again = try ConfigDocument.load(from: defaults, importing: file)
        #expect(!again.migrated && again.fields == doc.fields)
    }
    try withSettings(file: text) { defaults, file in
        try checkMigrated(ConfigDocument.load(from: defaults, importing: file), expected, stored: defaults)
    }
}

@Test func branchesSurviveASaveAndALoad() throws { try withSettings { defaults, file in
    var f = ConfigFields()
    f.merge.branches = branches(("dev", ""), ("staging", "merge-now"))
    try ConfigDocument(dictionary: [:]).save(f, to: defaults)
    let merge = try #require(stored(defaults)?["merge"] as? [String: Any])
    #expect(merge["branches"] as? [[String: String]] == [["base": "dev"], ["base": "staging", "label": "merge-now"]])
    #expect(merge["bases"] == nil && merge["require_label_by_base"] == nil)
    let back = try ConfigDocument.load(from: defaults, importing: file)
    #expect(!back.migrated && back.fields.merge.branches == f.merge.branches)
} }

@Test(arguments: ["0", "1", "0.0", #""paused""#, "null"])
func aMalformedStagingPauseFailsToLoad(value: String) {
    #expect(throws: ConfigError.wrongType("merge.staging_paused")) {
        try ConfigDocument(data: Data("{\"merge\":{\"staging_paused\":\(value)}}".utf8))
    }
}

@MainActor @Test(arguments: ["0", "false", "true"])
func aStoredStagingPauseControlsTheNextWrite(value: String) async throws {
    let s = try testSettings()
    defer { remove(s) }
    var active = ConfigFields()
    active.merge.enabled = true
    active.merge.bases = ["staging"]
    var pr = mergeablePR()
    pr.base = "staging"
    let snap = GitHubData.Snapshot(user: GitHubUser(login: "me", avatarURL: nil), prs: [pr], approveCandidates: [])
    let plan = Pass.plan(snap, config: active)
    let data = Data(#"{"merge":{"enabled":true,"branches":[{"base":"staging"}],"staging_paused":\#(value)}}"#.utf8)
    s.defaults.set(try JSONSerialization.jsonObject(with: data), forKey: ConfigDocument.defaultsKey)
    var writes = 0
    var recorded: [String] = []
    let stopped = await Pass.perform(plan, config: active, settings: {
        do { return (try ConfigDocument.load(from: s.defaults, importing: s.file).fields, nil) }
        catch { return (ConfigFields(), error.localizedDescription) }
    }, off: { nil }, write: { _ in
        writes += 1
        return nil
    }) { action, error in
        #expect(error == nil)
        recorded.append(action.line(done: true))
        return true
    }
    #expect(stopped == nil)
    #expect(writes == (value == "false" ? 1 : 0))
    let line = switch value {
    case "false": "merged \(pr.url) (merge)"
    case "true": "skip \(pr.url) (merge): staging automatic merges paused"
    default: "skip \(pr.url) (merge): cannot read current Auto Merge settings"
    }
    #expect(recorded == [line])
}

@Test func repositoriesAreSavedCheckedAndEmptyByDefault() throws {
    let old = try ConfigDocument(data: Data(sectioned.utf8))
    #expect(old.fields.approve.repos.isEmpty && old.fields.approve.allows(repo: "any/repo"))
    var f = old.fields
    f.approve.repos = [" Acme/api ", "acme-labs/*"]
    #expect(try ConfigDocument(dictionary: old.dictionary(with: f)).fields.approve.repos == ["Acme/api", "acme-labs/*"])
    #expect(throws: ConfigError.duplicate("acme/API")) { try Validation.add(repo: "acme/API", to: ["Acme/api"]) }
    for bad in ["acme", "acme/", "acme/a/b", "*/api", "acme/a*"] {
        #expect(throws: ConfigError.invalidRepo(bad)) { try Validation.add(repo: bad, to: []) }
        #expect(throws: ConfigError.invalidRepo(bad)) { try ConfigDocument(dictionary: ["approve": ["repos": [bad]]]) }
    }
    // A flat value keeps the list when the save moves it into the section.
    let moved = try ConfigDocument(dictionary: ["repos": ["acme/api"]])
    let out = try moved.dictionary(with: moved.fields)
    #expect(out["repos"] == nil && (out["approve"] as? [String: Any])?["repos"] as? [String] == ["acme/api"])
}

@Test func settingsSetsAndClearsTheLabelOfABase() throws {
    let doc = try ConfigDocument(data: Data(#"{"merge": {"branches": [{"base": "dev"}, {"base": "staging"}], "keep": 1}}"#.utf8))
    var f = doc.fields
    f.merge.setLabel(" merge-now ", for: "staging")
    #expect(f.merge.label(for: "staging") == "merge-now" && f.merge.label(for: "dev") == nil)
    #expect(try ConfigDocument(dictionary: doc.dictionary(with: f)).fields.merge.branches == branches(("dev", ""), ("staging", "merge-now")))
    f.merge.setLabel(" ", for: "staging")
    let cleared = try doc.dictionary(with: f)["merge"] as? [String: Any]
    #expect(cleared?["branches"] as? [[String: String]] == [["base": "dev"], ["base": "staging"]])
    #expect(cleared?["keep"] as? Int == 1)
}

@Test func aBaseListChangeKeepsTheLabelsOfTheBasesThatStay() throws {
    var m = MergeSettings()
    m.branches = branches(("dev", ""), ("staging", "merge-now"), ("main", "ship"))
    m.bases = ["main", "release", "staging"]
    #expect(m.branches == branches(("main", "ship"), ("release", ""), ("staging", "merge-now")))
    m.bases = ["main"]
    #expect(m.label(for: "staging") == nil)
}

@Test func validationTrimsTheBranchesAndRefusesABadBase() throws {
    var f = ConfigFields()
    f.merge.branches = branches((" staging ", " merge-now "))
    #expect(try Validation.validate(f).merge.branches == branches(("staging", "merge-now")))
    f.merge.branches = branches(("dev", ""), ("dev", "x"))
    #expect(throws: ConfigError.duplicate("dev")) { try Validation.validate(f) }
    f.merge.branches = branches(("bad name", ""))
    #expect(throws: ConfigError.invalidBranch("bad name")) { try Validation.validate(f) }
}

@Test func saveRefusesInvalidListAndLeavesTheSettings() throws { try withSettings(file: flat) { defaults, file in
    let doc = try ConfigDocument.load(from: defaults, importing: file)
    let before = try #require(stored(defaults)) as NSDictionary
    var f = doc.fields
    f.approve.authors.append("ALICE-X")
    #expect(throws: ConfigError.duplicate("ALICE-X")) { try doc.save(f, to: defaults) }
    f = doc.fields
    f.intervalMinutes = 0
    #expect(throws: ConfigError.invalidInterval(0)) { try doc.save(f, to: defaults) }
    #expect(stored(defaults) as NSDictionary? == before)
} }

@Test func loginRules() throws {
    for ok in ["a", "a1-b2", "A-b-C", String(repeating: "x", count: 39)] { #expect(Validation.isValidLogin(ok), "\(ok)") }
    for bad in ["", "-a", "a-", "a--b", "a b", "a_b", "a.b", String(repeating: "x", count: 40)] {
        #expect(!Validation.isValidLogin(bad), "\(bad)")
    }
    #expect(try Validation.add(login: "  bob  ", to: ["alice"]) == ["alice", "bob"])
    #expect(throws: ConfigError.duplicate("Alice")) { try Validation.add(login: "Alice", to: ["alice"]) }
    #expect(throws: ConfigError.empty) { try Validation.add(login: "   ", to: []) }
    #expect(throws: ConfigError.invalidLogin("a_b")) { try Validation.add(login: "a_b", to: []) }
}

@Test func branchRules() throws {
    #expect(try Validation.add(branch: " release/1.0 ", to: []) == ["release/1.0"])
    #expect(throws: ConfigError.invalidBranch("a b")) { try Validation.add(branch: "a b", to: []) }
    #expect(throws: ConfigError.duplicate("main")) { try Validation.add(branch: "main", to: ["main"]) }
    #expect(try Validation.add(keyword: "  do not approve ", to: []) == ["do not approve"])
    #expect(throws: ConfigError.duplicate("wip")) { try Validation.add(keyword: "wip", to: ["WIP"]) }
    #expect(throws: ConfigError.empty) { try Validation.add(keyword: " ", to: []) }
    #expect(try Validation.add(path: " /**/Migrations/** ", to: []) == ["**/Migrations/**"])
    #expect(try Validation.add(path: "! /**/*.Tests/**", to: []) == ["!**/*.Tests/**"])
    #expect(try Validation.add(path: "!/schema.sql", to: []) == ["!/schema.sql"])
    #expect(throws: ConfigError.empty) { try Validation.add(path: "!", to: []) }
    #expect(throws: ConfigError.duplicate("*.SQL")) { try Validation.add(path: "*.SQL", to: ["*.sql"]) }
}

@Test func intervalRules() throws {
    #expect(try Validation.interval(" 1440 ") == 1440)
    #expect(try Validation.interval("1") == 1)
    #expect(throws: ConfigError.invalidInterval(0)) { try Validation.interval("0") }
    #expect(throws: ConfigError.invalidInterval(1441)) { try Validation.interval("1441") }
    #expect(throws: ConfigError.notANumber("5m")) { try Validation.interval("5m") }
    #expect(throws: ConfigError.empty) { try Validation.interval("  ") }
}

@Test func mergeBaseDefaultsNeverIncludeProtectedBranches() {
    #expect(MergeSettings().bases.allSatisfy { !MergeSettings.protectedBases.contains($0) })
}

@Test func noFileAndNoSettingsReadAsDefaultsAndAFileMadeLaterIsNotImported() throws { try withSettings { defaults, file in
    let doc = try ConfigDocument.load(from: defaults, importing: file)
    #expect(doc.fields == ConfigFields())
    try Data(flat.utf8).write(to: file)
    defaults.removeObject(forKey: "houseRules")
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields == ConfigFields())
} }

@Test func aDeleteOfTheRulesAfterTheImportGivesEmptyRules() throws { try withSettings(file: flat) { defaults, file in
    let imported = try ConfigDocument.load(from: defaults, importing: file)
    #expect(imported.fields != ConfigFields())
    defaults.removeObject(forKey: "houseRules")
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields == ConfigFields())
} }

@Test func aFileImportsOneTimeAsIs() throws { try withSettings(file: flat) { defaults, file in
    let authors = ["alice-x", "BobX", "carol-x", "dave-x"]
    let doc = try ConfigDocument.load(from: defaults, importing: file)
    #expect(doc.fields.approve.authors == authors)
    #expect(stored(defaults)?["authors"] as? [String] == authors)
    try Data(#"{"authors": ["eve"]}"#.utf8).write(to: file)
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields.approve.authors == authors)
} }

@Test(arguments: [#"{"authors": "#, #"{"authors": "alice"}"#, #"{"future_key": {"a": [1, null]}}"#])
func aFileThatCannotBeReadImportsNothing(text: String) throws { try withSettings(file: text) { defaults, file in
    let error = #expect(throws: ConfigError.self) { try ConfigDocument.load(from: defaults, importing: file) }
    #expect(error?.errorDescription?.hasPrefix("Cannot read \(file.path): ") == true)
    #expect(defaults.object(forKey: "houseRules") == nil)
    #expect(defaults.object(forKey: "houseRulesImported") == nil)
} }

@Test func aNullNamesTheReason() throws { try withSettings(file: #"{"future_key": null}"#) { defaults, file in
    let error = #expect(throws: ConfigError.self) { try ConfigDocument.load(from: defaults, importing: file) }
    #expect(error?.errorDescription == "Cannot read \(file.path): It has a value that the settings cannot store, such as null.")
} }

@Test func aBadValueInTheSettingsIsAnErrorAndTheFileIsNotRead() throws { try withSettings(file: flat) { defaults, file in
    defaults.set("not rules", forKey: "houseRules")
    let error = #expect(throws: ConfigError.self) { try ConfigDocument.load(from: defaults, importing: file) }
    #expect(error?.errorDescription == #"Cannot read the House Rules settings: The value of "houseRules" has the wrong type."#)
    defaults.set(["merge": ["bases": "dev"]], forKey: "houseRules")
    #expect(throws: ConfigError.cannotRead("the House Rules settings", #"The value of "merge.bases" has the wrong type."#)) {
        try ConfigDocument.load(from: defaults, importing: file)
    }
    #expect(stored(defaults)?["authors"] == nil)
} }

/// SET-2, the one test here with the real settings system. Its suite lives for less than a second, so the old value that
/// `MemoryDefaults` describes has little time to come.
@Test func aDefaultsWriteFromOutsideTakesEffect() throws { try withSettings { _, file in
    let name = file.deletingLastPathComponent().appending(path: "settings").path
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try ConfigDocument(dictionary: [:]).save(ConfigFields(), to: defaults)
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields.intervalMinutes == 10)
    let write = Process()
    write.executableURL = URL(filePath: "/usr/bin/defaults")
    write.arguments = ["write", name, "houseRules", "<dict><key>interval_minutes</key><integer>7</integer></dict>"]
    try write.run()
    write.waitUntilExit()
    try #require(write.terminationStatus == 0)
    #expect(try ConfigDocument.load(from: defaults, importing: file).fields.intervalMinutes == 7)
} }

@Test func theReviewerIsReadTrimmedAndSaved() throws {
    let old = try ConfigDocument(dictionary: ["approve": ["authors": ["alice"]]])
    #expect(old.fields.approve.reviewer == "")
    var f = old.fields
    f.approve.reviewer = " bot:Checker \n"
    f = try Validation.validate(f)
    #expect(f.approve.reviewer == "bot:Checker")
    let saved = try old.dictionary(with: f)
    #expect((saved["approve"] as? [String: Any])?["reviewer"] as? String == "bot:Checker")
    #expect(try ConfigDocument(dictionary: saved).fields.approve.reviewer == "bot:Checker")
    #expect(throws: ConfigError.self) { try ConfigDocument(dictionary: ["approve": ["reviewer": 7]]) }
    #expect(try ConfigDocument(dictionary: ["approve": ["reviewer": " bot:Checker "]]).fields.approve.reviewer == "bot:Checker")
    // An empty reviewer means "approve", so a blank one must not become empty.
    #expect(throws: ConfigError.blankReviewer) { try ConfigDocument(dictionary: ["approve": ["reviewer": " \n"]]) }
    f.approve.reviewer = "  "
    #expect(throws: ConfigError.blankReviewer) { try Validation.validate(f) }
}

@Test func authorsOnRequestRoundTrip() throws {
    #expect(try ConfigDocument(data: Data(#"{"approve": {"authors": ["alice"]}}"#.utf8)).fields.approve.requestAuthors.isEmpty)
    #expect(try ConfigDocument(data: Data(#"{"request_authors": ["carol"]}"#.utf8)).fields.approve.requestAuthors == ["carol"])
    #expect(throws: ConfigError.wrongType("approve.request_authors")) {
        try ConfigDocument(data: Data(#"{"approve": {"request_authors": "carol"}}"#.utf8))
    }
    let doc = try ConfigDocument(data: Data(#"{"approve": {"request_authors": ["carol"], "authors": ["carol"]}}"#.utf8))
    var f = doc.fields
    f.approve.requestAuthors.append("hubot")
    let saved = try doc.dictionary(with: f)
    #expect((saved["approve"] as? [String: Any])?["request_authors"] as? [String] == ["carol", "hubot"])
    #expect(try ConfigDocument(dictionary: saved).fields == f)
    for (bad, error) in [("Carol", ConfigError.duplicate("Carol")), ("not a login", .invalidLogin("not a login"))] {
        var g = doc.fields
        g.approve.requestAuthors.append(bad)
        #expect(throws: error) { try doc.dictionary(with: g) }
    }
}
