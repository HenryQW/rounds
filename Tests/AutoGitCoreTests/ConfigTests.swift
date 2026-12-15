import Foundation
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

/// A defaults suite and a config.json path in a temp folder of its own, so a test never touches the app's settings, the
/// user's file or ~/Library/Preferences. The suite name is the path of its plist, which the system writes late.
private func testSettings() throws -> (defaults: UserDefaults, file: URL, name: String) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = folder.appending(path: "settings").path
    return (try #require(UserDefaults(suiteName: name)), folder.appending(path: "config.json"), name)
}

private func remove(_ s: (defaults: UserDefaults, file: URL, name: String)) {
    s.defaults.removePersistentDomain(forName: s.name)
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
    #expect(throws: ConfigError.notAnObject) { try ConfigDocument(data: Data("[1]".utf8)) }
}

@Test func labelsByBaseLoadTrimmedAndSurviveASave() throws {
    let text = #"{"merge": {"bases": ["dev", "staging"], "require_label_by_base": {" staging ": " merge-now "}}}"#
    let doc = try ConfigDocument(data: Data(text.utf8))
    #expect(doc.fields.merge.requireLabelByBase == ["staging": "merge-now"])
    let raw = try doc.dictionary(with: doc.fields)
    #expect((raw["merge"] as? [String: Any])?["require_label_by_base"] as? [String: String] == ["staging": "merge-now"])
}

@Test func settingsSetsAndClearsTheLabelOfABase() throws {
    let doc = try ConfigDocument(data: Data(#"{"merge": {"bases": ["dev", "staging"], "keep": 1}}"#.utf8))
    func saved(_ f: ConfigFields) throws -> [String: Any]? {
        try doc.dictionary(with: f)["merge"] as? [String: Any]
    }
    var f = doc.fields
    f.merge.requireLabelByBase = Validation.set(label: " merge-now ", forBase: "staging", in: f.merge.requireLabelByBase)
    #expect(try saved(f)?["require_label_by_base"] as? [String: String] == ["staging": "merge-now"])
    #expect(try ConfigDocument(dictionary: doc.dictionary(with: f)).fields.merge.requireLabelByBase == ["staging": "merge-now"])
    f.merge.requireLabelByBase = Validation.set(label: " ", forBase: "staging", in: f.merge.requireLabelByBase)
    let cleared = try saved(f)
    #expect(cleared?["require_label_by_base"] == nil)
    #expect(cleared?["keep"] as? Int == 1)
}

@Test func labelsByBaseRejectBadValues() {
    func load(_ map: String) throws { _ = try ConfigDocument(data: Data(#"{"merge": {"require_label_by_base": \#(map)}}"#.utf8)) }
    #expect(throws: ConfigError.wrongType("merge.require_label_by_base")) { try load(#"["staging"]"#) }
    #expect(throws: ConfigError.wrongType("merge.require_label_by_base")) { try load(#"{"staging": 1}"#) }
    #expect(throws: ConfigError.invalidBaseLabel(#"merge.require_label_by_base["staging"] is empty."#)) {
        try load(#"{"staging": "  "}"#)
    }
    #expect(throws: ConfigError.invalidBaseLabel(#"merge.require_label_by_base["bad name"] has "bad name", which is not a valid branch name."#)) {
        try load(#"{"bad name": "merge-now"}"#)
    }
    #expect(ConfigError.invalidBaseLabel(#"merge.require_label_by_base["staging"] is empty."#).errorDescription
        == #"merge.require_label_by_base["staging"] is empty."#)
}

@Test func labelsByBaseNeedAMergeBase() throws {
    let unknown = ConfigError.invalidBaseLabel(#"merge.require_label_by_base["Staging"] is not one of merge.bases."#)
    #expect(throws: unknown) {
        try ConfigDocument(data: Data(#"{"merge": {"bases": ["staging"], "require_label_by_base": {"Staging": "merge-now"}}}"#.utf8))
    }
    let file = #"{"merge": {"bases": ["dev", "staging"], "require_label_by_base": {"staging": "merge-now"}}}"#
    try withSettings(file: file) { defaults, file in
        let doc = try ConfigDocument.load(from: defaults, importing: file)
        let before = try #require(stored(defaults)) as NSDictionary
        var f = doc.fields
        f.merge.bases = ["dev"]
        #expect(ConfigError.baseLabelWithoutBase("staging").errorDescription == "Clear the label of staging first.")
        #expect(throws: ConfigError.baseLabelWithoutBase("staging")) { try doc.save(f, to: defaults) }
        #expect(stored(defaults) as NSDictionary? == before)
    }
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

@Test func aDefaultsWriteFromOutsideTakesEffect() throws {
    let s = try testSettings()
    defer { remove(s) }
    try ConfigDocument(dictionary: [:]).save(ConfigFields(), to: s.defaults)
    #expect(try ConfigDocument.load(from: s.defaults, importing: s.file).fields.intervalMinutes == 10)
    let write = Process()
    write.executableURL = URL(filePath: "/usr/bin/defaults")
    write.arguments = ["write", s.name, "houseRules", "<dict><key>interval_minutes</key><integer>7</integer></dict>"]
    try write.run()
    write.waitUntilExit()
    try #require(write.terminationStatus == 0)
    #expect(try ConfigDocument.load(from: s.defaults, importing: s.file).fields.intervalMinutes == 7)
}
