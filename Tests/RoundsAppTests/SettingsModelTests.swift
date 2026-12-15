import AutoGitCore
import Foundation
import Testing
@testable import AutoGit

/// A label typed in Settings goes on top of a change that another tool made to config.json since the page loaded.
@MainActor @Test func aBaseLabelKeepsTheLabelsAddedOnDisk() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "rounds-settings-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"merge": {"bases": ["dev", "staging"]}}"#.utf8).write(to: url)
    let model = SettingsModel(configURL: url)
    model.load()
    try Data(#"{"merge": {"bases": ["dev", "staging"], "require_label_by_base": {"staging": "merge-now"}}}"#.utf8).write(to: url)
    func type(_ text: String, for base: String) {
        model.text(.baseLabel(base)).wrappedValue = text
        model.commit(.baseLabel(base))
    }
    type("ship-it", for: "dev")
    #expect(model.fieldErrors.isEmpty)
    #expect(try ConfigDocument.load(from: url).fields.merge.requireLabelByBase == ["dev": "ship-it", "staging": "merge-now"])
    type(" ", for: "staging")
    #expect(try ConfigDocument.load(from: url).fields.merge.requireLabelByBase == ["dev": "ship-it"])
}

@MainActor @Test func theBasesNoteNamesTheLabelOfEachBase() {
    var m = MergeSettings()
    m.bases = ["dev", "develop", "staging"]
    m.requireLabelByBase = ["staging": "merge-now"]
    #expect(SettingsView.mergeBasesNote(m) == "Auto Merge merges PRs into dev and develop without you. staging needs the label merge-now.")
    m.bases = ["staging"]
    #expect(SettingsView.mergeBasesNote(m) == "staging needs the label merge-now.")
}
