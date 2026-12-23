import AppKit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing
@testable import AutoGit

/// The House Rules settings in a window that never shows, with the settings and the record in a temp folder.
@MainActor private final class HostedPages {
    let model: SettingsModel
    let workflow: WorkflowModel
    let window: NSWindow
    private let name: String
    private let folder: URL
    private let host: NSHostingView<SettingsView>

    init(_ page: AutoGitSettingsPage) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "settings").path
        model = SettingsModel(defaults: try #require(UserDefaults(suiteName: name)), importing: folder.appending(path: "config.json"))
        workflow = WorkflowModel(store: SharedStore(path: folder.appending(path: "auto-git.sqlite")))
        host = NSHostingView(rootView: SettingsView(model: model, workflow: workflow, content: .page(page)))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle()
    }

    func show(_ page: AutoGitSettingsPage) {
        host.rootView = SettingsView(model: model, workflow: workflow, content: .page(page))
        settle()
    }

    /// The settings that a restart of the app reads.
    var saved: ConfigFields {
        let again = SettingsModel(defaults: model.defaults, importing: model.importURL)
        again.load()
        return again.fields
    }

    func close() {
        window.contentView = nil
        model.defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }

    private func settle() {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }
}

@MainActor @Test func undoOnAnotherPageKeepsTheReviewer() throws {
    let pages = try HostedPages(.autoApprove)
    defer { pages.close() }
    pages.workflow.setReviewer("bot:Checker", settings: pages.model)
    #expect(pages.window.undoManager?.canUndo == true)
    pages.show(.autoMerge)
    pages.window.undoManager?.undo()
    #expect(pages.saved.approve.reviewer == "bot:Checker")
}

@MainActor @Test func undoOnAnotherPageKeepsTheInterval() throws {
    let pages = try HostedPages(.autoGit)
    defer { pages.close() }
    pages.model.change(\.intervalMinutes, 25)
    pages.show(.workflow)
    pages.window.undoManager?.undo()
    #expect(pages.saved.intervalMinutes == 25)
}

/// A draft saves when its page goes, and the page that comes next still has its own Undo.
@MainActor @Test func undoOnTheSamePageStillWorksAfterAPageChange() throws {
    let pages = try HostedPages(.autoGit)
    defer { pages.close() }
    pages.model.drafts[.interval] = "25"
    pages.show(.autoApprove)
    pages.window.undoManager?.undo()
    #expect(pages.saved.intervalMinutes == 25)
    pages.workflow.setReviewer("bot:Checker", settings: pages.model)
    pages.window.undoManager?.undo()
    #expect(pages.saved.approve.reviewer.isEmpty && pages.saved.intervalMinutes == 25)
}

/// An owner sheet that is open when its page goes does not come back with the page.
@MainActor @Test func anOwnerSheetGoesWithItsPage() throws {
    let pages = try HostedPages(.workflow)
    defer { pages.close() }
    pages.workflow.edit(nil, routes: [])
    pages.show(.autoMerge)
    #expect(pages.workflow.draft == nil)
}
