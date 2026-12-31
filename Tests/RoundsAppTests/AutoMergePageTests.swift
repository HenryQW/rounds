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
        window.setContentSize(NSSize(width: 700, height: 1000))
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
