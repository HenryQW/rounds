import AppKit
import AutoGitCore
import SwiftUI
import Testing
@testable import AutoGit
@testable import RoundsUI

private struct Paint {
    let appearance: NSAppearance

    func color(_ color: Color, over under: NSColor? = nil) -> NSColor {
        var top = NSColor.clear
        appearance.performAsCurrentDrawingAppearance { top = NSColor(color).usingColorSpace(.sRGB) ?? .clear }
        guard let under else { return top }
        let a = top.alphaComponent
        func mix(_ t: CGFloat, _ u: CGFloat) -> CGFloat { t * a + u * (1 - a) }
        return NSColor(srgbRed: mix(top.redComponent, under.redComponent), green: mix(top.greenComponent, under.greenComponent),
                       blue: mix(top.blueComponent, under.blueComponent), alpha: 1)
    }

    func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func light(_ c: NSColor) -> CGFloat {
            func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent) + 0.05
        }
        return max(light(a), light(b)) / min(light(a), light(b))
    }
}

@Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
@MainActor func theColoursOfAPRRowCanBeRead(_ name: NSAppearance.Name) throws {
    let paint = Paint(appearance: try #require(NSAppearance(named: name)))
    let window = paint.color(Color(nsColor: .windowBackgroundColor))
    let grounds = [("window", window), ("hover", paint.color(.primary.opacity(Fill.hover), over: window)),
                   ("box", paint.color(.primary.opacity(Fill.lifted), over: window))]
    for (text, color) in RowMark.Tone.allCases.map({ ("\($0)", $0.textColor) }) + [("quiet", .quiet)] {
        for (ground, under) in grounds {
            let ratio = paint.contrast(paint.color(color, over: under), under)
            #expect(ratio >= 4.5, "\(text) on \(ground): \(ratio)")
        }
    }
    let grey = paint.color(Color(nsColor: .unemphasizedSelectedContentBackgroundColor), over: window), accent = paint.color(Color(nsColor: .selectedContentBackgroundColor))
    for (text, color, under) in [("words", Color.primary, grey), ("quiet", .quiet, grey), ("words", .white, accent), ("quiet", PRRowView.selectedQuiet, accent)] {
        let ratio = paint.contrast(paint.color(color, over: under), under)
        #expect(ratio >= 4.5, "\(text) in a selected row: \(ratio)")
    }
    // A grey mark is plain (`RowMark.status`), so it has no tile.
    for tone in RowMark.Tone.allCases where tone != .muted {
        let tile = paint.color(.tile(tone.nsColor), over: window), ratio = paint.contrast(paint.color(.glyph(tone.nsColor), over: tile), tile)
        #expect(ratio >= 3, "glyph of \(tone): \(ratio)")
    }
}
