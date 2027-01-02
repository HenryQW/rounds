import AppKit
@testable import AutoGit
@testable import AutoGitCore
import Foundation
import SwiftUI
import Testing

/// The bars have the colour that means "merged" (D83), not the accent, which means selection. "More" repos stay grey.
@MainActor @Test func theBarsOfMergedArePurple() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = SharedStore(path: folder.appending(path: "auto-git.sqlite")), now = Date()
    let prs = (1...12).map { i in
        MergedPR(repo: "acme/api", number: i, title: "fix", url: URL(string: "https://github.com/acme/api/pull/\(i)")!,
                 createdAt: now.addingTimeInterval(-Double(i) * 6 * 86_400 - 3600), mergedAt: now.addingTimeInterval(-Double(i) * 6 * 86_400))
    }
    // The record covers the range and is new, so the page asks GitHub nothing.
    try store.get().saveMerged(prs, covering: DateInterval(start: now.addingTimeInterval(-400 * 86_400), end: now), at: now)
    let window = PageWindow(contentRect: NSRect(x: -20_000, y: 0, width: 730, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    let host = NSHostingView(rootView: MergedPage(model: MergedModel(store: store)))
    window.contentView = host
    defer { window.contentView = nil }
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    host.layoutSubtreeIfNeeded()
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    var purple = 0, blue = 0
    for x in stride(from: 0, to: image.pixelsWide, by: 4) {
        for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
            guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.saturationComponent > 0.5 else { continue }
            if (0.75...0.88).contains(c.hueComponent) { purple += 1 } else if (0.5...0.7).contains(c.hueComponent) { blue += 1 }
        }
    }
    #expect(purple > 500 && blue == 0, "purple \(purple), blue \(blue)")
}

/// A long name has the room that it needs, and the bars keep half of the card.
@MainActor @Test func theNameColumnIsAsWideAsTheLongestNameUpToHalfOfTheCard() {
    #expect(MergedPage.nameWidth(longest: 90, list: 634) == 90)
    #expect(MergedPage.nameWidth(longest: 290, list: 634) == 290)
    #expect(MergedPage.nameWidth(longest: 400, list: 634) == 317)
    #expect(MergedPage.nameWidth(longest: 290, list: 274) == 160)
}
