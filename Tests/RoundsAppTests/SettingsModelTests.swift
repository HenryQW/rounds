import AutoGitCore
import Foundation
import Testing
@testable import AutoGit

/// A defaults suite of its own and a config.json path in the temp folder that does not exist, so a test never touches
/// the app's settings or the user's file. The caller removes the suite.
private func testSettings() throws -> (defaults: UserDefaults, file: URL, name: String) {
    let name = "rounds-test-\(UUID())"
    return (try #require(UserDefaults(suiteName: name)), FileManager.default.temporaryDirectory.appending(path: "\(name).json"), name)
}

/// A label typed in Settings goes on top of a change that another tool made to the settings since the page loaded.
@MainActor @Test func aBaseLabelKeepsTheLabelsAddedOutside() throws {
    let (defaults, file, name) = try testSettings()
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(["merge": ["bases": ["dev", "staging"]]], forKey: "houseRules")
    let model = SettingsModel(defaults: defaults, importing: file)
    model.load()
    defaults.set(["merge": ["bases": ["dev", "staging"], "require_label_by_base": ["staging": "merge-now"]]], forKey: "houseRules")
    func type(_ text: String, for base: String) {
        model.text(.baseLabel(base)).wrappedValue = text
        model.commit(.baseLabel(base))
    }
    type("ship-it", for: "dev")
    #expect(model.fieldErrors.isEmpty)
    func saved() throws -> [String: String] {
        try ConfigDocument.load(from: defaults, importing: file).fields.merge.requireLabelByBase
    }
    #expect(try saved() == ["dev": "ship-it", "staging": "merge-now"])
    type(" ", for: "staging")
    #expect(try saved() == ["dev": "ship-it"])
}

@MainActor @Test func theBasesNoteNamesTheLabelOfEachBase() {
    var m = MergeSettings()
    m.bases = ["dev", "develop", "staging"]
    m.requireLabelByBase = ["staging": "merge-now"]
    #expect(SettingsView.mergeBasesNote(m) == "Auto Merge merges PRs into dev and develop without you. staging needs the label merge-now.")
    m.bases = ["staging"]
    #expect(SettingsView.mergeBasesNote(m) == "staging needs the label merge-now.")
}
