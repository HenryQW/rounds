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
