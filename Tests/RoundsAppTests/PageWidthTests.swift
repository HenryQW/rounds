import AppKit
@testable import AutoGit
import AutoGitCore
import RoundsUI
import SwiftUI
import Testing

private let rulePages: [AutoGitSettingsPage] = [.autoApprove, .autoMerge, .workflow]

@MainActor private func resize(_ page: Hosted, _ width: Double, _ height: Double = 480) {
    page.window.setContentSize(NSSize(width: width, height: height))
    page.settle()
}

/// The left edge of the text, and the right edge of the first control, in the page.
@MainActor private func edges(_ page: Hosted, title: String) throws -> (left: Double, right: Double) {
    let x = page.window.frame.minX
    let text = try #require(page.elements.first { $0.label == title || $0.text == title }, "\(title)")
    let control = try #require(page.views.first { $0 is NSSwitch })
    return (text.frame.minX - x, control.convert(control.bounds, to: nil).maxX)
}

@MainActor @Test func eachSettingsPageStartsAtTheSameLeftEdgeAndOnlyARulePageGrows() throws {
    Element.turnOn()
    let page = try Hosted(.autoGit) { _ in }
    defer { page.close() }
    var rights: [String: [Double]] = [:]
    for (name, isWide) in [("General", false), ("Auto Merge", true)] {
        page.show(SettingsPageForm(name, "What the page is for.", isWide: isWide) { Section { Toggle("Switch", isOn: .constant(true)) } })
        for width in [420.0, 730, 1470] {
            resize(page, width)
            let (left, right) = try edges(page, title: name)
            #expect(abs(left - 30) < 1.5, "\(name) \(width): \(left)")
            rights[name, default: []].append(right)
        }
    }
    let native = try #require(rights["General"]), wide = try #require(rights["Auto Merge"])
    // The same card in a window of the first size, then 684 pt and 960 pt at most.
    #expect(abs(native[0] - wide[0]) < 1.5 && abs(native[1] - wide[1]) < 1.5, "\(native) \(wide)")
    #expect(native[2] <= 20 + 704 && abs(wide[2] - (20 + 960 - 10)) < 1.5, "\(native) \(wide)")
}

@MainActor @Test func aRulePageScrollsToTheFieldThatGetsTheFocus() throws {
    let page = try Hosted(.autoMerge) { _ in }
    defer { page.close() }
    resize(page, 640, 260)
    let field = try #require(page.fields.max { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY })
    let clip = try #require(field.enclosingScrollView).contentView
    func isInView() -> Bool { clip.convert(clip.bounds, to: nil).contains(field.convert(field.bounds, to: nil)) }
    #expect(!isInView())
    page.window.makeFirstResponder(field)
    page.settle(0.5)
    #expect(isInView())
}

@MainActor @Test func openingResizingAndLeavingARulePageSavesNothing() throws {
    let page = try Hosted(.autoGit) { $0.merge.branches = [MergeBranch(base: "dev")] }
    defer { page.close() }
    let saved = try #require(page.model.defaults.object(forKey: ConfigDocument.defaultsKey) as? NSObject)
    for rule in rulePages {
        page.show(rule)
        for width in [420.0, 1470, 730] { resize(page, width) }
        page.show(.autoGit)
        #expect(page.model.defaults.object(forKey: ConfigDocument.defaultsKey) as? NSObject == saved, "\(rule)")
    }
    #expect(page.orca.sent.isEmpty)
}
