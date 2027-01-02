import AppKit
import Foundation
import Testing
@testable import Rounds
import RoundsUI

/// One picture of a page, in points from the left edge of the page.
private struct PagePicture {
    /// The width of the sidebar and the height of the toolbar.
    static let sidebar = 230.0, top = 56.0
    /// Between the edge of a card and its content, past its round corner.
    static let ground = PageLayout.margin + 10.5
    let width: Double, height: Double
    private let pixels: [UInt8], columns: Int, scale: Double

    init(_ url: URL) throws {
        let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        (columns, width, height) = (image.pixelsWide, image.size.width - Self.sidebar, image.size.height)
        scale = Double(columns) / image.size.width
        let columns = columns
        var bytes = [UInt8](repeating: 0, count: columns * image.pixelsHigh)
        let space = CGColorSpaceCreateDeviceGray()
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: columns, height: image.pixelsHigh, bitsPerComponent: 8, bytesPerRow: columns,
                                          space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue), let picture = image.cgImage else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: columns, height: image.pixelsHigh))
            return true
        }
        try #require(drawn)
        pixels = bytes
    }

    private func grey(_ x: Double, _ y: Double) -> Int { Int(pixels[Int(y * scale) * columns + Int((x + Self.sidebar) * scale)]) }
    private var step: Double { 1 / scale }

    /// The top and the bottom of each card, on a line between the edge of a card and its content.
    var cards: [ClosedRange<Double>] {
        var found: [ClosedRange<Double>] = [], start: Double?
        for y in stride(from: Self.top, to: height, by: step) {
            if grey(Self.ground, y) < 253 { start = start ?? y } else if let top = start {
                found.append(top...y)
                start = nil
            }
        }
        // A card that goes out of the window has no bottom.
        found += start.map { [$0...height] } ?? []
        // The line between the tabs and the page that scrolls is not a card.
        return found.filter { $0.upperBound - $0.lowerBound > 2 }
    }

    /// The left and the right edge of a card. The line is in its padding, where it has no content.
    func edges(_ card: ClosedRange<Double>) -> (left: Double, right: Double) {
        let y = card.lowerBound + 8
        // The corner of the card is round: 8 pt under the top it is 0.7 pt in.
        let inside = stride(from: 1, to: width - 1, by: step).filter { grey($0, y) < 253 }
        return (inside.first ?? 0, (inside.last ?? 0) + step)
    }

    /// The first and the last point of each line that is not the ground, which is the page or a card. A divider is not content.
    func content(in lines: ClosedRange<Double>, from start: Double = PageLayout.margin + 1) -> [(y: Double, left: Double, right: Double)] {
        stride(from: lines.lowerBound, to: min(lines.upperBound, height - 1), by: step).compactMap { y in
            let ground = grey(Self.ground, y)
            func isMark(_ x: Double) -> Bool { abs(grey(x, y) - ground) > 12 && grey(x, y) < 250 }
            guard let first = stride(from: start, to: width - 1, by: step).first(where: isMark),
                  let last = stride(from: width - 1 - step, through: first, by: -step).first(where: isMark) else { return nil }
            let isDivider = last - first > 200 && stride(from: first, through: last, by: 7).allSatisfy(isMark)
            return isDivider ? nil : (y, first, last + step)
        }
    }

    /// Whether the toolbar has words after the state of Automation, where the tabs are. The glass is not in the picture, its words are.
    var hasTabs: Bool {
        stride(from: 260, to: width / 2 + 120, by: step).contains { x in stride(from: 20, to: 36, by: step).contains { abs(grey(x, $0) - grey(x, 8)) > 40 } }
    }

    /// The fields of a card, on a line near their right end: white between two lines of the card.
    func fields(in card: ClosedRange<Double>, x: Double) -> [ClosedRange<Double>] {
        var found: [ClosedRange<Double>] = [], start: Double?
        for y in stride(from: card.lowerBound + 2, to: card.upperBound - 2, by: step) {
            if grey(x, y) > 252 { start = start ?? y } else if let top = start {
                if y - top > 16 { found.append(top...y) }
                start = nil
            }
        }
        return found
    }

    /// The middle of the name and of the control of a row. nil for a row with no control, which is the part at its right
    /// that 24 pt or more of ground divides from the rest.
    func middles(of row: ClosedRange<Double>, left: Double, right: Double) -> (name: Double, control: Double)? {
        let ground = grey(Self.ground, row.lowerBound), lines = Array(stride(from: row.lowerBound, through: row.upperBound, by: step))
        func isMark(_ x: Double, _ y: Double) -> Bool { abs(grey(x, y) - ground) > 12 && grey(x, y) < 250 }
        func middle(_ part: ClosedRange<Double>) -> Double {
            let marked = lines.filter { y in stride(from: part.lowerBound, through: part.upperBound, by: step).contains { isMark($0, y) } }
            return ((marked.first ?? 0) + (marked.last ?? 0)) / 2
        }
        var empty = 0.0
        for x in stride(from: right, through: left, by: -step) {
            let isEmpty = !lines.contains { isMark(x, $0) }
            if !isEmpty, empty >= 24 { return (middle(left...x), middle(x + empty...right)) }
            empty = isEmpty ? empty + step : 0
        }
        return nil
    }
}

/// Every page of the sidebar in the default and a large window, drawn by the app itself in demo mode, so it reads no
/// data and no setting of the user. A page that is new in `SettingsPage` is in the pictures with no change here.
@Suite struct PageLayoutTests {
    private static let sizes = ["960x908", "1700x1000"]

    private static func draw() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "rounds-pages-\(UUID())")
        // One app for each size, at the same time.
        let apps = try sizes.map { size in
            let app = Process()
            // The app is beside the test bundle.
            app.executableURL = Bundle(for: PageWindow.self).bundleURL.deletingLastPathComponent().appending(path: "Rounds")
            app.arguments = ["--demo", "--demo-house-rules", "--demo-review", "bot", "--demo-appearance", "light", "--demo-pages", folder.path,
                             "--demo-sizes", size, "-AppleShowScrollBars", "WhenScrolling"]
            app.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
            try app.run()
            return app
        }
        for app in apps { app.waitUntilExit() }
        try #require(apps.allSatisfy { $0.terminationStatus == 0 })
        return folder
    }

    @Test func eachPageHasOneWidthOneSetOfGapsAndItsControlsOnOneEdge() throws {
        let folder = try Self.draw()
        defer { try? FileManager.default.removeItem(at: folder) }
        var failures: [String] = []
        for size in Self.sizes {
            for page in SettingsPage.allCases {
                let picture = try PagePicture(folder.appending(path: "\(size)/\(page.rawValue).png"))
                // A smaller picture hides a fault that only the large window has.
                let drawn = "\(Int(picture.width + PagePicture.sidebar))x\(Int(picture.height))"
                if drawn != size { failures.append("\(page.rawValue) \(size): the picture is \(drawn)") }
                failures += check(picture, "\(page.rawValue) \(size)", page, markRoom: [.awake, .dark].contains(page) ? 6 : 0)
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    /// The pages with columns, a chart or a list of their own. On each other page a row is a name and its control, also on a new page.
    private static let ownColumns: Set<SettingsPage> = [.myPRs, .activity, .merged, .quota, .history, .notifications, .autoApprove, .autoMerge, .workflow]

    /// The lines of text in `lines`, from the top of the letters to the bottom.
    private func texts(_ lines: [(y: Double, left: Double, right: Double)]) -> [ClosedRange<Double>] {
        lines.reduce(into: []) { found, line in
            if let last = found.last, line.y - last.upperBound <= 2 { found[found.count - 1] = last.lowerBound...line.y } else { found.append(line.y...line.y) }
        }
    }

    /// `markRoom`: the empty edge of a state mark with no fill, as on a page whose first card says that nothing is on.
    private func check(_ page: PagePicture, _ name: String, _ kind: SettingsPage, markRoom: Double) -> [String] {
        let left = PageLayout.margin, right = min(left + PageLayout.card, page.width - left)
        let cards = page.cards, all = page.content(in: PagePicture.top + 4...page.height)
        var failures: [String] = []
        func expect(_ what: String, _ value: Double?, _ range: ClosedRange<Double>) {
            if value.map(range.contains) != true { failures.append("\(name): \(what) is \(value.map { "\($0)" } ?? "missing"), not in \(range)") }
        }
        if page.hasTabs != kind.row.hasTabs { failures.append("\(name): the toolbar has \(page.hasTabs ? "" : "no ")tabs") }
        // One place, with and without tabs.
        expect("top of the title", all.first?.y, 82...86)
        // From the top of the capitals to the last line before the summary: 14 pt, or 18 pt with a tail.
        let title = zip(all, all.dropFirst()).first { $1.y - $0.y > 1 }?.0.y
        expect("height of the title", title.map { $0 - all[0].y }, 13...20)
        expect("left edge of the content", all.map(\.left).min(), left + PageLayout.inset - 1...left + PageLayout.inset + 1.5)
        // A button has 2 pt of clear edge, and a screen with one pixel a point, as of a CI runner, puts it on a whole point.
        expect("right edge of the controls", all.map(\.right).max(), right - PageLayout.inset - 3...right - PageLayout.inset + 1.5)
        // Not the last points of a card that goes out of the window.
        for card in cards where card.upperBound - card.lowerBound > PageLayout.group {
            let edges = page.edges(card)
            expect("left edge of a card", edges.left, left - 1...left + 1)
            expect("right edge of a card", edges.right, right - 1...right + 1)
            let first = all.first { $0.y > card.lowerBound + 1 }
            let padding = kind == .quota ? PageLayout.listRow : PageLayout.row
            if card.upperBound < page.height { expect("padding over the first row", first.map { $0.y - card.lowerBound }, padding - 1...padding + 14) }
        }
        var controls = 0
        // A control ends on the edge of the controls, and a text on it or well before it. Two rows of a card have 24 pt between their contents.
        for card in cards {
            var row: (y: Double, right: Double)?, last = 0.0
            func end() {
                guard let row else { return }
                let middles = Self.ownColumns.contains(kind) ? nil : page.middles(of: row.y...last, left: left + PageLayout.inset, right: row.right)
                if let middles {
                    controls += 1
                    expect("middle of the control from the middle of its name at \(row.y)", middles.control - middles.name, -4...4)
                }
                if middles != nil || row.right > right - PageLayout.inset - 16 {
                    expect("right edge of the row at \(row.y)", row.right, right - PageLayout.inset - 3...right - PageLayout.inset + 1.5)
                }
            }
            let lines = all.filter { card.contains($0.y) }
            if !lines.isEmpty {
                expect("left edge of the content of the card at \(card.lowerBound)", lines.map(\.left).min(), left + PageLayout.inset - 1...left + PageLayout.inset + 2 + markRoom)
            }
            for line in lines {
                if line.y - last > 16 {
                    end()
                    row = nil
                }
                row = (row?.y ?? line.y, max(row?.right ?? 0, line.right))
                last = line.y
            }
            end()
        }
        // The edge, the delay, the alert and Select All. The check box of a display is at the left of its name.
        if kind == .pill { expect("number of controls at the right", Double(controls), 4...4) }
        // A help line is clearly nearer to its own field than to what comes next.
        if kind == .autoApprove {
            // Without the line that joins the steps.
            let all = page.content(in: PagePicture.top + 4...page.height, from: 260)
            var helps = 0
            for card in cards.dropFirst() {
                for field in page.fields(in: card, x: right - PageLayout.inset - 12) {
                    let under = texts(all.filter { $0.y > field.upperBound + 2 && $0.y < card.upperBound })
                    // Two lines of one text have up to 7 pt between their letters.
                    guard let first = under.first, first.lowerBound - field.upperBound < PageLayout.field,
                          let end = zip(under, under.dropFirst()).first(where: { $1.lowerBound - $0.upperBound > 8 })?.0 else { continue }
                    helps += 1
                    let next = under.first { $0.lowerBound > end.upperBound }!.lowerBound
                    expect("gap after the help line at \(first.lowerBound), from its gap of \(first.lowerBound - field.upperBound)", next - end.upperBound, (first.lowerBound - field.upperBound) * 1.4...200)
                }
            }
            expect("number of help lines under a field", Double(helps), 3...12)
        }
        let top = texts(all.filter { $0.y < (cards.first?.lowerBound ?? page.height) })
        guard let summary = top.dropFirst().first else { return failures + ["\(name): no summary"] }
        expect("top of the summary", summary.lowerBound, 107...111)
        // A list has no card: its first heading is a fill of 4 pt round its words.
        let heading = all.filter { $0.y < (cards.first?.lowerBound ?? summary.upperBound + 1) }
        expect("gap under the heading", (cards.first?.lowerBound ?? all.first { $0.y > (heading.last?.y ?? 0) + 15 }?.y).map { $0 - (heading.last?.y ?? 0) },
               cards.isEmpty ? PageLayout.heading + 4...PageLayout.heading + 14 : PageLayout.heading...PageLayout.heading + 7)
        for (card, next) in zip(cards, cards.dropFirst()) {
            let words = all.filter { card.upperBound < $0.y && $0.y < next.lowerBound }.map(\.y)
            guard let first = words.first, let last = words.last else {
                expect("gap between two cards", next.lowerBound - card.upperBound, PageLayout.cards - 1...PageLayout.cards + 1)
                continue
            }
            // A line of text has about 3 pt over and under its letters.
            let isFooter = first - card.upperBound < PageLayout.group
            expect("gap after a card", first - card.upperBound, isFooter ? PageLayout.header...PageLayout.header + 6 : PageLayout.group...PageLayout.group + 6)
            expect("gap before a card", next.lowerBound - last, isFooter ? PageLayout.cards...PageLayout.cards + 6 : PageLayout.header - 1...PageLayout.header + 6)
        }
        return failures
    }
}
