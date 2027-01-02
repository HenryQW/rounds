import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
@testable import RoundsUI
import SwiftUI
import Testing

private let newline = #selector(NSResponder.insertNewline(_:)), delete = #selector(NSResponder.deleteBackward(_:))
private let here = NSRange(location: NSNotFound, length: 0)
private let all = ["dev", "staging merge-now", "release ship-it"]
private let releaseGoes = "You removed release and its label ship-it.", undoes = " Command-Z brings back both."
private let releaseHasNone = "release had the label ship-it and has no label now. Auto Merge merges into it without you."

private func branches(_ list: [String]) -> [MergeBranch] {
    list.map { $0.split(separator: " ") }.map { MergeBranch(base: String($0[0]), label: $0.count > 1 ? String($0[1]) : "") }
}

@MainActor extension Hosted {
    fileprivate convenience init(bases: [String] = all, _ change: (inout MergeSettings) -> Void = { _ in }) throws {
        Element.turnOn()
        try self.init(.autoMerge) {
            $0.merge.enabled = true
            $0.merge.branches = branches(bases)
            change(&$0.merge)
        }
        // The full page: the parts of a scroll bar are buttons with no name.
        window.setContentSize(NSSize(width: 700, height: 1200))
        settle()
    }

    fileprivate func storeBases(_ list: [String]) {
        storeFields { $0.merge.branches = branches(list) }
    }

    fileprivate func expect(_ list: [String], typed: String? = nil, _ lines: String..., at place: SourceLocation = #_sourceLocation) throws {
        let want = branches(list)
        #expect(saved.merge.branches == want, sourceLocation: place)
        #expect(try shows("Base branches") == want.map(\.base) + (typed.map { ["text:\($0)"] } ?? []), sourceLocation: place)
        #expect(elements.filter { $0.role == "AXTextField" && $0.label.hasPrefix("Label for ") }.map(\.label) == want.map { "Label for \($0.base)" }, sourceLocation: place)
        for branch in want { #expect(try plainField("Label for \(branch.base)").stringValue == branch.label, sourceLocation: place) }
        let said = texts.filter { $0.hasPrefix("You removed ") || $0.contains(" had the label ") }
        #expect(said == lines, sourceLocation: place)
    }

    fileprivate func deleteBase(_ base: String) throws {
        let i = try #require(shows("Base branches").firstIndex(of: base))
        try edit("Base branches").setSelectedRange(NSRange(location: i, length: 1))
        settle()
        try key(delete)
    }

    fileprivate func add(_ base: String) throws {
        try type(base, in: "Base branches")
        try key(newline)
    }

    fileprivate func typeLabel(_ text: String, for base: String) throws {
        window.makeFirstResponder(try plainField("Label for \(base)"))
        settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        for c in text { editor.insertText(String(c), replacementRange: here) }
        settle()
    }
}

@MainActor @Test func aRemovedBaseTakesItsLabelAndUndoBringsBackBoth() throws {
    let list = ["dev", "release ship-it", "staging merge-now"], page = try Hosted(bases: list)
    defer { page.close() }
    try page.expect(list)
    try page.deleteBase("release")
    try page.expect(["dev", "staging merge-now"], releaseGoes + undoes)
    page.undo()
    try page.expect(list)
    page.undo(redo: true)
    try page.expect(["dev", "staging merge-now"], releaseGoes + undoes)
    page.undo()
    try page.expect(list)
}

@MainActor @Test func aBaseThatIsTypedAgainHasNoLabelAndTheWarningFollowsTheLabel() throws {
    let page = try Hosted()
    defer { page.close() }
    let none = ["dev", "staging merge-now", "release"]
    try page.deleteBase("release")
    try page.add("release")
    try page.expect(none, releaseHasNone)
    try page.typeLabel("go", for: "release")
    try page.key(newline)
    page.window.makeFirstResponder(nil)
    page.settle()
    try page.expect(["dev", "staging merge-now", "release go"])
    page.undo()
    try page.expect(none, releaseHasNone)
    page.undo()
    page.undo()
    try page.expect(all)
}

@MainActor @Test func theWarningOfPausedStagingDoesNotSayThatItMerges() throws {
    let page = try Hosted { $0.stagingPaused = true }
    defer { page.close() }
    try page.deleteBase("staging")
    try page.add("staging")
    try page.expect(["dev", "release ship-it", "staging"], "staging had the label merge-now and has no label now.")
}

@MainActor @Test func textThatIsNotABaseKeepsTheBasesAndTheirLabels() throws {
    let page = try Hosted()
    defer { page.close() }
    let editor = try page.edit("Base branches"), board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("main, production", forType: .string)
    #expect(editor.readSelection(from: board))
    page.settle()
    try page.expect(all, typed: "main, production")
    try page.key(newline)
    try page.expect(all, typed: "main, production")
    try page.key(#selector(NSResponder.deleteToBeginningOfLine(_:)))
    try page.add("release")
    #expect(page.model.mergeBases.error == "\"release\" is already in the list.")
    try page.expect(all, typed: "release")
    page.window.makeFirstResponder(nil)
    page.settle()
    try page.expect(all, typed: "release")
    page.show(.autoApprove)
    page.show(.autoMerge)
    try page.expect(all, typed: "release")
}

@MainActor @Test func theLostLabelsAndUndoEndWithThePage() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.deleteBase("release")
    try page.deleteBase("staging")
    try page.add("staging")
    try page.expect(["dev", "staging"], releaseGoes, "staging had the label merge-now and has no label now. Auto Merge merges into it without you.")
    page.show(.autoApprove)
    page.show(.autoMerge)
    try page.expect(["dev", "staging"])
    page.window.undoManager?.undo()
    page.settle()
    try page.expect(["dev", "staging"])
}

@MainActor @Test func theLineSaysCommandZOnlyWhileItIsTrue() throws {
    let page = try Hosted()
    defer { page.close() }
    let left = ["dev", "staging merge-now"]
    try page.deleteBase("release")
    try page.type("ma", in: "Base branches")
    try page.expect(left, typed: "ma", releaseGoes)
    page.undo()
    try page.expect(left, releaseGoes + undoes)
    try page.toggle("Delete branch")
    try page.expect(left, releaseGoes)
}

@MainActor @Test func oneUndoBringsBackABranchThatWentWithTheTypedText() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.type("ma", in: "Base branches")
    try page.edit("Base branches").setSelectedRange(NSRange(location: 2, length: 3))
    page.settle()
    try page.key(delete)
    try page.expect(["dev", "staging merge-now"], releaseGoes + undoes)
    page.undo()
    try page.expect(all)
}

@MainActor @Test func aChangeFromOutsideEndsUndoAndIsNotWhatYouRemoved() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.deleteBase("release")
    page.storeBases(["dev", "staging merge-now", "main go"])
    page.model.load()
    page.settle()
    try page.expect(["dev", "staging merge-now", "main go"], releaseGoes)
    page.undo()
    try page.expect(["dev", "staging merge-now", "main go"], releaseGoes)
    page.storeBases(["dev", "release ship-it"])
    page.model.load()
    page.settle()
    try page.expect(["dev", "release ship-it"])
    page.storeBases(["dev"])
    page.model.load()
    page.settle()
    try page.expect(["dev"])
}

/// The page does not know of the outside change before the Undo, which must then write nothing.
@MainActor @Test func undoDoesNotWriteOverAnOutsideChange() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.deleteBase("release")
    page.storeBases(["dev", "main go"])
    page.undo()
    try page.expect(["dev", "main go"], releaseGoes)
}

@MainActor @Test func aTypedLabelSavesBeforeItsBaseGoesAndComesBackWithIt() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.typeLabel("typed", for: "release")
    try page.deleteBase("release")
    try page.expect(["dev", "staging merge-now"], "You removed release and its label typed." + undoes)
    page.undo()
    try page.expect(["dev", "staging merge-now", "release typed"])
}

/// A label that was refused stays in its field with no focus. The bad name of another list refuses each save but a removal.
@MainActor @Test(arguments: [false, true]) func aRefusedLabelGoesWithItsBase(outside: Bool) throws {
    let page = try Hosted()
    defer { page.close() }
    func store(_ bases: [String], authors: [String]) {
        page.model.defaults.set(["merge": ["enabled": true, "branches": bases.map { ["base": $0] }], "approve": ["authors": authors]], forKey: "houseRules")
        page.model.load()
        page.settle()
    }
    store(["dev", "release"], authors: ["bad_name"])
    try page.typeLabel("old", for: "release")
    try page.key(newline)
    #expect(page.model.fieldErrors[.baseLabel("release")] != nil && page.saved.merge.branches == branches(["dev", "release"]))
    if outside {
        store(["dev"], authors: [])
    } else {
        try page.deleteBase("release")
        page.model.change(\.approve.authors, [])
        page.settle()
    }
    try page.expect(["dev"])
    try page.add("release")
    try page.expect(["dev", "release"])
    page.show(.autoApprove)
    #expect(page.saved.merge.branches == branches(["dev", "release"]))
}

@MainActor @Test(arguments: 1...4) func undoInALabelFieldLeavesTheLabelThatShows(steps: Int) throws {
    let page = try Hosted()
    defer { page.close() }
    try page.typeLabel("typed", for: "dev")
    try page.key(newline)
    try page.expect(["dev typed", "staging merge-now", "release ship-it"])
    for redo in [false, false, true, true].prefix(steps) {
        page.undo(redo: redo)
        #expect(page.saved.merge.branches.dropFirst() == branches(all).dropFirst())
    }
    page.window.makeFirstResponder(nil)
    page.settle()
    let label = page.saved.merge.label(for: "dev")
    try page.expect(["dev" + (label.map { " \($0)" } ?? "")] + all.dropFirst())
}

@MainActor private func orange(_ page: Hosted, _ text: String) throws -> Int {
    let frame = try #require(page.elements.first { $0.text == text || $0.label == text }, "\(text)").frame, view = page.window.contentView!
    let bounds = view.convert(page.window.convertFromScreen(frame), from: nil)
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
    view.cacheDisplay(in: bounds, to: image)
    var count = 0
    for x in 0..<image.pixelsWide {
        for y in 0..<image.pixelsHigh {
            if let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5, c.redComponent - c.blueComponent > 0.3 { count += 1 }
        }
    }
    return count
}

@MainActor @Test func aProtectedBaseWithNoLabelIsARisk() throws {
    let page = try Hosted(bases: ["dev", "staging"])
    defer { page.close() }
    #expect(try orange(page, "Auto Merge merges PRs into dev and staging without you.") > 20)
    try page.typeLabel("go", for: "staging")
    try page.key(newline)
    #expect(try orange(page, "Auto Merge merges PRs into dev without you. staging needs the label go.") == 0)
    page.undo()
    page.model.change(\.merge.stagingPaused, true)
    page.settle()
    #expect(try orange(page, "Auto Merge merges PRs into dev without you.") == 0)
}

@MainActor @Test func aBaseInOtherCaseIsRefused() throws {
    let page = try Hosted()
    defer { page.close() }
    try page.add("Release")
    try page.expect(all, typed: "Release")
    #expect(page.model.mergeBases.error == "\"release\" is already in the list.")
}

@MainActor @Test func theNoteOfTheBasesFollowsTheRequiredLabelAndTheSwitch() {
    func note(_ list: [String], label: String = "", on: Bool = true) -> String? {
        var s = MergeSettings()
        (s.enabled, s.branches, s.requireLabel) = (on, branches(list), label)
        return SettingsView.mergeBasesNote(s)
    }
    let list = ["dev", "develop", "staging merge-now"]
    #expect(note(list) == "Auto Merge merges PRs into dev and develop without you. staging needs the label merge-now.")
    #expect(note(list, label: "ready") == "Auto Merge merges PRs into dev and develop with the label ready. staging needs the labels ready and merge-now.")
    #expect(note(list, label: "merge-now") == "Auto Merge merges PRs into dev and develop with the label merge-now. staging needs the label merge-now.")
    #expect(note(["dev"], on: false) == "When it is on, Auto Merge merges PRs into dev without you.")
}

@MainActor @Test func theLineOfABaseThatCameBackIsOrangeAndSaysWhatMergesNow() throws {
    let had = "release had the label ship-it and has no label now."
    for (label, on, rest) in [("", true, " Auto Merge merges into it without you."), ("ready", true, " A PR into it needs only the label ready."),
                              ("", false, " When it is on, Auto Merge merges into it without you.")] {
        let page = try Hosted { ($0.requireLabel, $0.enabled) = (label, on) }
        defer { page.close() }
        try page.deleteBase("release")
        try page.add("release")
        #expect(page.texts.contains(had + rest))
        #expect(try orange(page, had + rest) > 20)
    }
}

@MainActor @Test func aProtectedBaseWaitsForTheRequiredLabelSoItIsNoRisk() throws {
    let page = try Hosted(bases: ["staging"]) { $0.requireLabel = "ready" }
    defer { page.close() }
    #expect(try orange(page, "Auto Merge merges PRs into staging with the label ready.") == 0)
}

/// The settings with a name in another list that refuses each save but a removal.
@MainActor private func badName(_ page: Hosted) {
    page.model.defaults.set(["merge": ["enabled": true, "branches": [["base": "dev"], ["base": "release", "label": "ship-it"]]], "approve": ["authors": ["bad_name"]]],
                            forKey: "houseRules")
    page.model.load()
    page.settle()
}

@MainActor @Test func theLineDoesNotSayCommandZWhenTheUndoIsRefused() throws {
    let page = try Hosted()
    defer { page.close() }
    badName(page)
    try page.deleteBase("release")
    try page.expect(["dev"], releaseGoes)
}

@MainActor @Test func aLabelThatIsNotSavedSaysWhyUnderItsField() throws {
    let page = try Hosted(), why = "\"bad_name\" is not a valid GitHub login."
    defer { page.close() }
    badName(page)
    func lines() -> [CGFloat] { page.elements.filter { ($0.label + $0.text).hasPrefix(why) }.map(\.frame.midY) }
    #expect(lines().isEmpty)
    for name in ["Label for release", "Required label"] {
        let field = try page.plainField(name)
        page.window.makeFirstResponder(field)
        page.settle()
        let editor = try #require(page.window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("typed", replacementRange: here)
        try page.key(newline)
        let bottom = try page.window.convertToScreen(page.plainField(name).convert(field.bounds, to: nil)).minY
        #expect(lines().contains { $0 < bottom && $0 > bottom - 40 }, "\(name)")
    }
}

/// The names are hidden from VoiceOver, so the points of the name say if it is dimmed.
@MainActor @Test func theNamesOfWhereFollowTheSwitchOfAutoMerge() throws {
    func name(merge: Bool, review: Bool) throws -> Data {
        let page = try Hosted { $0.enabled = merge }
        defer { page.close() }
        page.model.change(\.approve.enabled, review)
        page.settle()
        let view = page.window.contentView!, field = try page.field("Base branches"), frame = view.convert(field.bounds, from: field)
        let bounds = NSRect(x: frame.minX - 106, y: frame.midY - 10, width: 96, height: 20)
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
        view.cacheDisplay(in: bounds, to: image)
        return try #require(image.tiffRepresentation)
    }
    let on = try name(merge: true, review: true)
    #expect(try name(merge: true, review: false) == on)
    #expect(try name(merge: false, review: true) != on)
}

@MainActor @Test func eachMergeControlSavesItsOwnSetting() throws {
    let page = try Hosted()
    defer { page.close() }
    var expected = page.saved
    func check(_ name: String, _ change: (inout MergeSettings) -> Void) {
        change(&expected.merge)
        #expect(page.saved == expected, "\(name)")
    }
    try page.add("main")
    check("Base branches") { $0.branches.append(MergeBranch(base: "main")) }
    try page.typeLabel("go", for: "main")
    try page.key(newline)
    check("Label for main") { $0.branches[3].label = "go" }
    for (now, button, next) in [("Active", "Pause Staging", "Paused"), ("Paused", "Resume Staging", "Active")] {
        #expect(page.texts.contains("Staging: Automatic merges: \(now)"))
        try #require(page.elements.first { $0.isButton && $0.label == button }).press()
        page.settle()
        check(button) { $0.stagingPaused.toggle() }
        #expect(page.texts.contains("Staging: Automatic merges: \(next)"))
    }
    #expect(page.texts.contains("Off: a PR without checks is not green."))
    try page.toggle("No checks")
    check("No checks") { $0.allowWithoutChecks.toggle() }
    #expect(page.texts.contains("A PR with no checks counts as green."))
    try page.toggle("Delete branch")
    check("Delete branch") { $0.deleteBranch.toggle() }
    page.window.makeFirstResponder(try page.plainField("Required label"))
    try #require(page.window.firstResponder as? NSTextView).insertText("ready", replacementRange: here)
    try page.key(newline)
    check("Required label") { $0.requireLabel = "ready" }
    try page.toggle("Merge my PRs")
    check("Merge my PRs") { $0.enabled.toggle() }
}

@MainActor @Test func tabGoesDownAutoMergeAndEachControlHasItsName() throws {
    let page = try Hosted()
    defer { page.close() }
    let names = ["Base branches", "Label for dev", "Label for staging", "Label for release", "Required label"]
    let controls = page.elements.filter { ["AXTextField", "AXCheckBox", "AXButton"].contains($0.role) && !$0.label.hasPrefix("Remove ") }
    #expect(controls.map(\.label) == ["Merge my PRs"] + names[..<4] + ["Pause Staging", "No checks", "Required label", "Delete branch"])
    let fields = try [page.field("Base branches")] + names.dropFirst().map(page.plainField)
    try page.edit("Base branches")
    for field in fields {
        #expect((page.window.firstResponder as? NSTextView)?.delegate === field)
        try page.key(#selector(NSResponder.insertTab(_:)))
        while let next = page.window.firstResponder, !(next is NSTextView), next !== page.window { page.window.selectNextKeyView(nil) }
    }
    for text in ["Authors: Only you", "Green CI: Always", "Also needed: Approved, not a draft, clean merge state, no open review thread",
                 "Action: Merge it with the method of the repo"] + AutoMergeRule(page.model.fields).steps.flatMap(\.outcomes).map(\.phrase) {
        #expect(page.texts.contains(text), "\(text)")
    }
}

// MARK: The steps against the pass

private func mergeConfig(_ change: (inout MergeSettings) -> Void) -> ConfigFields {
    var c = ConfigFields()
    c.merge.enabled = true
    change(&c.merge)
    return c
}

private let everyCondition = mergeConfig {
    $0.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "go")]
    ($0.stagingPaused, $0.requireLabel, $0.deleteBranch) = (true, "ready", true)
}

private func step(_ c: MergeCheck) -> AutoMergeRule.Step {
    switch c {
    case .staging, .base, .baseLabel: .place
    case .draft, .ci, .approval, .mergeState, .threads, .label, .method: .when
    }
}

private let mergeConfigs = [
    everyCondition,
    mergeConfig { _ in },
    mergeConfig { $0.branches = [] },
    mergeConfig { $0.allowWithoutChecks = true },
    mergeConfig { ($0.branches, $0.stagingPaused) = ([MergeBranch(base: "staging")], true) },
    // A pause with no staging base, and a base label that is the required label: neither is a check.
    mergeConfig { ($0.branches, $0.stagingPaused, $0.requireLabel) = ([MergeBranch(base: "dev", label: "ready")], true, "ready") },
]

@Test(arguments: mergeConfigs)
func theAutoMergeStepsGiveTheBlocksOfThePass(_ c: ConfigFields) {
    var given: [AutoMergeRule.Step: Set<String>] = [:]
    for base in ["dev", "staging", "other"] {
        for labels in [[], ["ready"], ["go"], ["ready", "go"]] {
            for block in prVariants("acme/api", base: base, labels: labels).flatMap({ MergeRules.blocks($0, settings: c.merge) }) {
                let outcome = switch RowMark.Tone(reason: block.text) {
                case .failed: "Failed"
                case .needsUser: "Needs you"
                default: "Waits"
                }
                // "Clean merge state" on the page covers a state that has no text of its own.
                let reason = block == .mergeState("HAS_HOOKS") ? "merge state not known yet" : block.stepReason
                given[step(block.check), default: []].insert("\(outcome): \(reason)")
            }
        }
    }
    let rule = AutoMergeRule(c)
    var told: [AutoMergeRule.Step: Set<String>] = [:]
    for step in AutoMergeRule.Step.allCases {
        for outcome in rule[step].outcomes {
            #expect(Set(outcome.reasons).count == outcome.reasons.count && outcome.reasons.allSatisfy { outcome.phrase.contains($0) })
            told[step, default: []].formUnion(outcome.reasons.map { "\(outcome.part.title): \($0)" })
        }
    }
    #expect(told == (c.merge.bases.isEmpty ? [:] : given))
    #expect(rule.steps.allSatisfy { $0.part.isOff == c.merge.bases.isEmpty })
}

@Test func theAutoMergeStepsSayTheirWords() {
    func texts(_ step: AutoMergeRule.Step, _ c: ConfigFields) -> [String] { AutoMergeRule(c)[step].outcomes.map { "\($0.part.title) \($0.text)" } }
    #expect(texts(.place, everyCondition) == ["Waits other base, staging paused", "Needs you base label missing"])
    #expect(texts(.when, mergeConfig { _ in }) == [
        "Waits CI running, no checks, draft, needs approval, blocked by branch protection, merge state not known yet",
        "Needs you changes requested, behind base, open thread, unknown method",
        "Failed CI failing, merge conflicts, or CI is green but GitHub says that a check is not",
    ])
}

@Test func theStateOfAutoMergeSaysWhyNothingMerges() {
    let staging = [MergeBranch(base: "staging")], pass = "A pass runs every 10 min while Automation runs. My PRs shows every reason."
    for (state, c) in [
        ("Off: the settings below have no effect.", mergeConfig { ($0.enabled, $0.branches) = (false, []) }),
        ("Auto Merge has no base branch, so it merges nothing.", mergeConfig { $0.branches = [] }),
        ("Staging is the only base branch and it is paused, so Auto Merge merges nothing.", mergeConfig { ($0.branches, $0.stagingPaused) = (staging, true) }),
        (pass, mergeConfig { $0.branches = staging }),
        (pass, everyCondition),
    ] { #expect(AutoMergeRule(c).state == state) }
    let off = AutoMergeRule(mergeConfig { $0.enabled = false })
    #expect(off.steps.allSatisfy { $0.part.isOff && $0.outcomes.isEmpty })
}
