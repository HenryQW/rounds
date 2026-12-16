import AutoGitCore
import Foundation
import Testing
@testable import AutoGit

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

@MainActor @Test func aBaseLabelKeepsTheLabelsAddedOutside() throws {
    let s = try testSettings()
    defer { remove(s) }
    let (defaults, file) = (s.defaults, s.file)
    defaults.set(["merge": ["branches": [["base": "dev"], ["base": "staging"]]]], forKey: "houseRules")
    let model = SettingsModel(defaults: defaults, importing: file)
    model.load()
    defaults.set(["merge": ["branches": [["base": "dev"], ["base": "staging", "label": "merge-now"]]]], forKey: "houseRules")
    func type(_ text: String, for base: String) {
        model.text(.baseLabel(base)).wrappedValue = text
        model.commit(.baseLabel(base))
    }
    type("ship-it", for: "dev")
    #expect(model.fieldErrors.isEmpty)
    func saved() throws -> [MergeBranch] {
        try ConfigDocument.load(from: defaults, importing: file).fields.merge.branches
    }
    #expect(try saved() == [MergeBranch(base: "dev", label: "ship-it"), MergeBranch(base: "staging", label: "merge-now")])
    type(" ", for: "staging")
    #expect(try saved() == [MergeBranch(base: "dev", label: "ship-it"), MergeBranch(base: "staging")])
}

@MainActor @Test func theBasesNoteNamesTheLabelOfEachBase() {
    var m = MergeSettings()
    m.branches = [MergeBranch(base: "dev"), MergeBranch(base: "develop"), MergeBranch(base: "staging", label: "merge-now")]
    #expect(SettingsView.mergeBasesNote(m) == "Auto Merge merges PRs into dev and develop without you. staging needs the label merge-now.")
    m.bases = ["staging"]
    #expect(SettingsView.mergeBasesNote(m) == "staging needs the label merge-now.")
}

@MainActor @Test func aChangeSavesToTheSettingsAndLoadsBack() throws {
    let s = try testSettings()
    defer { remove(s) }
    let (defaults, file) = (s.defaults, s.file)
    let model = SettingsModel(defaults: defaults, importing: file)
    model.load()
    #expect(model.loadError == nil)
    try model.save(\.intervalMinutes, 15)
    try model.save(\.merge.bases, ["dev", "release"])
    #expect(defaults.dictionary(forKey: "houseRules")?["interval_minutes"] as? Int == 15)
    let again = SettingsModel(defaults: defaults, importing: file)
    again.load()
    #expect(again.fields.intervalMinutes == 15 && again.fields.merge.bases == ["dev", "release"])
}

@MainActor @Test func aFileThatCannotBeImportedShowsItsPathAndSavesNothing() throws {
    let s = try testSettings()
    defer { remove(s) }
    let (defaults, file) = (s.defaults, s.file)
    try Data(#"{"authors": "alice"}"#.utf8).write(to: file)
    let model = SettingsModel(defaults: defaults, importing: file)
    model.load()
    #expect(model.loadError == #"Cannot read \#(file.path): The value of "authors" has the wrong type."#)
    try model.save(\.intervalMinutes, 15)
    #expect(defaults.object(forKey: "houseRules") == nil)
}

@MainActor @Test func stagingPauseSurvivesMigrationAndUnrelatedSettingsChanges() throws {
    let s = try testSettings()
    defer { remove(s) }
    let (defaults, file) = (s.defaults, s.file)
    defaults.set(["merge": ["enabled": true, "bases": ["dev", "staging"], "require_label": "ready",
                            "require_label_by_base": ["staging": "merge-now"]]], forKey: "houseRules")
    let model = SettingsModel(defaults: defaults, importing: file)
    model.load()
    #expect(model.loadError == nil)
    #expect(!model.fields.merge.stagingPaused)
    model.binding(\.merge.stagingPaused).wrappedValue = true
    try model.save(\.intervalMinutes, 15)

    let reopened = SettingsModel(defaults: defaults, importing: file)
    reopened.load()
    let merge = reopened.fields.merge
    #expect(merge.enabled && merge.stagingPaused)
    #expect(merge.branches == [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "merge-now")])
    #expect(merge.requireLabel == "ready")
    #expect(reopened.fields.intervalMinutes == 15)
    reopened.binding(\.merge.stagingPaused).wrappedValue = false
    #expect(try !ConfigDocument.load(from: defaults, importing: file).fields.merge.stagingPaused)
}
