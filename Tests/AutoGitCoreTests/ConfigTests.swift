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

private func tempFile(_ text: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "config-\(UUID()).json")
    try Data(text.utf8).write(to: url)
    return url
}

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

@Test func migrationKeepsValuesAndUnknownKeys() throws {
    let url = try tempFile(flat)
    defer { try? FileManager.default.removeItem(at: url) }
    let doc = try ConfigDocument.load(from: url)
    try doc.save(doc.fields, to: url)
    let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    #expect(raw["authors"] == nil && raw["skip_drafts"] == nil)
    #expect((raw["future_key"] as? [String: Any])?["a"] as? [Int] == [1, 2])
    let approve = try #require(raw["approve"] as? [String: Any])
    #expect(approve["approve_without_checks"] as? Bool == true)
    #expect(approve["skip_drafts"] as? Bool == false)
    #expect(approve["review_body"] as? String == "")
    #expect(approve["skip_keywords"] as? [String] == [])
    #expect(approve["skip_paths"] as? [String] == [])
    let back = try ConfigDocument.load(from: url)
    #expect(!back.isFlat)
    #expect(back.fields == doc.fields)
}

@Test func sectionedFileKeepsKeysInsideSections() throws {
    let url = try tempFile(sectioned)
    defer { try? FileManager.default.removeItem(at: url) }
    let doc = try ConfigDocument.load(from: url)
    #expect(!doc.fields.approve.enabled && doc.fields.merge.enabled && doc.fields.intervalMinutes == 5)
    #expect(doc.fields.merge.method == ["o/r": "squash"])
    var f = doc.fields
    f.merge.bases.append("develop")
    try doc.save(f, to: url)
    let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    #expect((raw["approve"] as? [String: Any])?["extra_in_section"] as? Int == 7)
    #expect(raw["future_key"] as? Bool == true)
    #expect(try ConfigDocument.load(from: url).fields.merge.bases == ["dev", "develop"])
}

@Test func wrongTypesAreErrors() {
    #expect(throws: ConfigError.wrongType("authors")) { try ConfigDocument(data: Data(#"{"authors": "alice"}"#.utf8)) }
    #expect(throws: ConfigError.wrongType("merge.bases")) { try ConfigDocument(data: Data(#"{"merge": {"bases": "dev"}}"#.utf8)) }
    #expect(throws: ConfigError.notAnObject) { try ConfigDocument(data: Data("[1]".utf8)) }
}

@Test func labelsByBaseLoadTrimmedAndSurviveASave() throws {
    let text = #"{"merge": {"bases": ["dev", "staging"], "require_label_by_base": {" staging ": " merge-now "}}}"#
    let doc = try ConfigDocument(data: Data(text.utf8))
    #expect(doc.fields.merge.requireLabelByBase == ["staging": "merge-now"])
    let raw = try #require(JSONSerialization.jsonObject(with: doc.encoded(with: doc.fields)) as? [String: Any])
    #expect((raw["merge"] as? [String: Any])?["require_label_by_base"] as? [String: String] == ["staging": "merge-now"])
}

@Test func settingsSetsAndClearsTheLabelOfABase() throws {
    let doc = try ConfigDocument(data: Data(#"{"merge": {"bases": ["dev", "staging"], "keep": 1}}"#.utf8))
    func saved(_ f: ConfigFields) throws -> [String: Any]? {
        let raw = try JSONSerialization.jsonObject(with: doc.encoded(with: f)) as? [String: Any]
        return raw?["merge"] as? [String: Any]
    }
    var f = doc.fields
    f.merge.requireLabelByBase = Validation.set(label: " merge-now ", forBase: "staging", in: f.merge.requireLabelByBase)
    #expect(try saved(f)?["require_label_by_base"] as? [String: String] == ["staging": "merge-now"])
    #expect(try ConfigDocument(data: doc.encoded(with: f)).fields.merge.requireLabelByBase == ["staging": "merge-now"])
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
        == #"config.json: merge.require_label_by_base["staging"] is empty."#)
}

@Test func labelsByBaseNeedAMergeBase() throws {
    let unknown = ConfigError.invalidBaseLabel(#"merge.require_label_by_base["Staging"] is not one of merge.bases. Clear the label of Staging or add the base."#)
    #expect(throws: unknown) {
        try ConfigDocument(data: Data(#"{"merge": {"bases": ["staging"], "require_label_by_base": {"Staging": "merge-now"}}}"#.utf8))
    }
    let url = try tempFile(#"{"merge": {"bases": ["dev", "staging"], "require_label_by_base": {"staging": "merge-now"}}}"#)
    defer { try? FileManager.default.removeItem(at: url) }
    let before = try Data(contentsOf: url)
    var f = try ConfigDocument.load(from: url).fields
    f.merge.bases = ["dev"]
    #expect(throws: ConfigError.invalidBaseLabel(#"merge.require_label_by_base["staging"] is not one of merge.bases. Clear the label of staging or add the base."#)) {
        try ConfigDocument.load(from: url).save(f, to: url)
    }
    #expect(try Data(contentsOf: url) == before)
}

@Test func saveRefusesInvalidListAndLeavesFile() throws {
    let url = try tempFile(flat)
    defer { try? FileManager.default.removeItem(at: url) }
    let doc = try ConfigDocument.load(from: url)
    var f = doc.fields
    f.approve.authors.append("ALICE-X")
    #expect(throws: ConfigError.duplicate("ALICE-X")) { try doc.save(f, to: url) }
    f = doc.fields
    f.intervalMinutes = 0
    #expect(throws: ConfigError.invalidInterval(0)) { try doc.save(f, to: url) }
    #expect(try Data(contentsOf: url) == Data(flat.utf8))
}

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

@Test func missingFileReadsAsDefaults() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/config.json")
    #expect(try ConfigDocument.load(from: url).fields == ConfigFields())
}
