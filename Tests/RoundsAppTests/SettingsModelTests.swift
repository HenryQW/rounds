import AutoGitCore
import CoreFoundation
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

@MainActor @Test func aStagingPauseChangesOnlyItsKeyInLoadableLegacySettings() throws {
    let s = try testSettings()
    defer { remove(s) }
    let legacy = """
        {"approve":{"enabled":false,"authors":["Alice","alice"],"extra":7},
         "merge":{"enabled":true,"bases":["dev","staging"],"require_label":"ready",
                  "require_label_by_base":{"staging":"merge-now"},"extra":"keep"},
         "future":{"value":1}}
        """
    try Data(legacy.utf8).write(to: s.file)
    let model = SettingsModel(defaults: s.defaults, importing: s.file)
    model.load()
    try #require(model.loadError == nil)
    let key = ConfigDocument.defaultsKey
    var external = try #require(s.defaults.dictionary(forKey: key))
    external["future"] = ["value": true]
    s.defaults.removeObject(forKey: key)
    s.defaults.set(external, forKey: key)

    func futureType(_ raw: [String: Any]) throws -> CFTypeID {
        let value = try #require((raw["future"] as? [String: Any])?["value"] as? NSNumber)
        return CFGetTypeID(value)
    }
    let storedExternal = try #require(s.defaults.dictionary(forKey: key))
    #expect(try futureType(storedExternal) == CFBooleanGetTypeID())

    let undo = UndoManager()
    undo.groupsByEvent = false
    model.undoManager = undo
    var shown: [Bool] = []
    model.onStagingPauseChange = { shown.append($0.stagingPaused) }
    undo.beginUndoGrouping()
    do {
        defer { undo.endUndoGrouping() }
        try model.save(\.merge.stagingPaused, true)
    }

    func checkSavedPause(_ paused: Bool) throws {
        var expected = external
        var merge = try #require(expected["merge"] as? [String: Any])
        merge["staging_paused"] = paused
        expected["merge"] = merge
        let saved = try ConfigDocument.load(from: s.defaults, importing: s.file)
        #expect((saved.raw as NSDictionary).isEqual(to: expected))
        #expect(try futureType(saved.raw) == CFBooleanGetTypeID())
        #expect(saved.fields.merge.label(for: "staging") == "merge-now")
        #expect(saved.fields.merge.requireLabel == "ready")
        #expect(model.fields.merge.stagingPaused == paused)
    }
    try checkSavedPause(true)
    undo.undo()
    try checkSavedPause(false)
    undo.redo()
    try checkSavedPause(true)
    #expect(shown == [true, false, true])

    #expect(throws: ConfigError.duplicate("alice")) { try model.save(\.intervalMinutes, 15) }
    #expect(throws: ConfigError.duplicate("alice")) {
        try model.save {
            $0.intervalMinutes = 15
            $0.merge.stagingPaused = false
        }
    }
    try checkSavedPause(true)

    var latest = try #require(s.defaults.dictionary(forKey: key))
    latest["future"] = ["value": 1]
    s.defaults.removeObject(forKey: key)
    s.defaults.set(latest, forKey: key)
    undo.undo()
    let saved = try ConfigDocument.load(from: s.defaults, importing: s.file)
    #expect(!undo.canRedo)
    #expect(saved.fields.merge.stagingPaused)
    #expect(try futureType(saved.raw) == CFNumberGetTypeID())
}

@MainActor @Test func undoKeepsAnUnreadablePauseWrittenOutsideSettings() throws {
    let s = try testSettings()
    defer { remove(s) }
    let key = ConfigDocument.defaultsKey
    s.defaults.set(["merge": ["enabled": true, "branches": [["base": "staging"]]]], forKey: key)
    let model = SettingsModel(defaults: s.defaults, importing: s.file)
    model.load()
    let undo = UndoManager()
    undo.groupsByEvent = false
    model.undoManager = undo
    undo.beginUndoGrouping()
    do {
        defer { undo.endUndoGrouping() }
        try model.save(\.merge.stagingPaused, true)
    }

    var external = try #require(s.defaults.dictionary(forKey: key))
    var merge = try #require(external["merge"] as? [String: Any])
    merge["staging_paused"] = 1
    external["merge"] = merge
    s.defaults.removeObject(forKey: key)
    s.defaults.set(external, forKey: key)
    #expect(throws: ConfigError.self) { try ConfigDocument.load(from: s.defaults, importing: s.file) }
    undo.undo()

    #expect(!undo.canRedo)
    #expect(model.loadError != nil)
    #expect(model.fields.merge.stagingPaused)
    #expect(throws: ConfigError.self) { try ConfigDocument.load(from: s.defaults, importing: s.file) }
}

/// The entries that Remove takes out of a list of authors, one step for each click, and what stays.
@MainActor @Test(arguments: ["authors", "request_authors"], [
    (["@x", "Alice"], [["@x"]], ["Alice"]),
    (["@x", "a b", "Alice"], [["@x"], ["a b"]], ["Alice"]),
    (["", "Alice"], [[""]], ["Alice"]),
    (["Alice", "alice"], [["alice"]], ["Alice"]),
] as [([String], [Set<String>], [String])])
func aBadStoredAuthorCanBeRemoved(key: String, repair: (stored: [String], removes: [Set<String>], left: [String])) throws {
    let s = try testSettings()
    defer { remove(s) }
    // The bad entry of another list must not keep this one in.
    let other = key == "authors" ? "request_authors" : "authors"
    s.defaults.set(["approve": [key: repair.stored, other: ["@y"]]], forKey: "houseRules")
    let model = SettingsModel(defaults: s.defaults, importing: s.file)
    model.load()
    let paths: [String: WritableKeyPath<ConfigFields, [String]>] = ["authors": \.approve.authors, "request_authors": \.approve.requestAuthors]
    let list = try #require(paths[key]), second = try #require(paths[other])
    #expect(throws: ConfigError.self) { try model.save(\.intervalMinutes, 15) }
    #expect(throws: ConfigError.self) { try model.save(list, model.fields[keyPath: list] + ["@z"]) }
    for gone in repair.removes { try model.save(list, model.fields[keyPath: list].filter { !gone.contains($0) }) }
    try model.save(second, [])
    try model.save(\.intervalMinutes, 15)
    let saved = try ConfigDocument.load(from: s.defaults, importing: s.file).fields
    #expect(saved.approve.enabled && saved[keyPath: list] == repair.left && saved[keyPath: second].isEmpty && saved.intervalMinutes == 15)
}

@MainActor @Test func anOwnerOnWorkflowCanBeRemovedBesideABadEntry() throws {
    let s = try testSettings()
    defer { remove(s) }
    s.defaults.set(["approve": ["authors": ["@y"]], "events": ["routes": [["repo": "acme/*", "recipient": "bot:Builder"]]]], forKey: "houseRules")
    let model = SettingsModel(defaults: s.defaults, importing: s.file)
    model.load()
    #expect(model.fields.events.routes.count == 1)
    try model.save(\.events.routes, [])
    #expect(try ConfigDocument.load(from: s.defaults, importing: s.file).fields.events.routes.isEmpty)
}
