import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AutoGit

@Test func aNameGetsTheSameTagColourOnEachLaunch() {
    #expect(TagColor(name: "dev") == .blue)
    #expect(TagColor(name: "develop") == .yellow)
    #expect(TagColor(name: "staging") == .red)
    #expect(TagColor(name: "merge-now") == .green)
    #expect(Set(["main", "dev", "develop", "staging", "production"].map(TagColor.init(name:))).count == 5)
}

/// WCAG contrast of two sRGB colours; a colour with alpha is put over `over` first.
private func contrast(_ a: NSColor, _ b: NSColor, over: NSColor? = nil) -> Double {
    func srgb(_ c: NSColor, over base: [Double] = [1, 1, 1]) -> [Double] {
        let c = c.usingColorSpace(.sRGB)!
        return [c.redComponent, c.greenComponent, c.blueComponent].enumerated()
            .map { Double($1) * c.alphaComponent + base[$0] * (1 - c.alphaComponent) }
    }
    let base = over.map { srgb($0) } ?? [1, 1, 1]
    func lum(_ c: NSColor) -> Double {
        zip(srgb(c, over: base).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }, [0.2126, 0.7152, 0.0722]).map(*).reduce(0, +)
    }
    let l = [lum(a), lum(b)].sorted()
    return (l[1] + 0.05) / (l[0] + 0.05)
}

@MainActor @Test func tagColoursAreReadableOnTheirRows() {
    for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            for tag in TagColor.allCases {
                let text = NSColor(tag.branchText)
                for row in NSColor.alternatingContentBackgroundColors {
                    #expect(contrast(text, row, over: .controlBackgroundColor) >= 4.5, "\(name.rawValue) \(tag) branch text")
                }
                let fill = NSColor.controlBackgroundColor.usingColorSpace(.sRGB)!.blended(withFraction: 0.15, of: tag.nsColor.usingColorSpace(.sRGB)!)!
                #expect(contrast(NSColor.labelColor, fill, over: fill) >= 4.5, "\(name.rawValue) \(tag) pill text")
            }
        }
    }
}
