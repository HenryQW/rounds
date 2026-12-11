import AppKit
import SwiftUI

/// The author's picture and line at the foot of the Settings sidebar; "Henry" is a link to henry.wang in the site's
/// cobalt (Evidence Blue in dark mode, for contrast on a dark sidebar).
public struct Signature: View {
    /// henry.wang's Decisive Cobalt, oklch(0.488 0.217 264.4); in dark mode its Evidence Blue, oklch(0.77 0.116 264.4).
    private static let cobalt = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x8F / 255, green: 0xB3 / 255, blue: 1, alpha: 1) // style-ok: the author link colour
            : NSColor(srgbRed: 0x1D / 255, green: 0x4E / 255, blue: 0xD8 / 255, alpha: 1) // style-ok: the author link colour
    }

    public init() {}

    public var body: some View {
        HStack(spacing: 8) {
            Bundle.main.image(forResource: "henry").map { Image(nsImage: $0).resizable().frame(width: 24, height: 24).clipShape(.circle) }
            Text("Made with [Henry](https://henry.wang) by AI 🤖.").font(.caption).lineLimit(1).fixedSize()
                .tint(Color(nsColor: Self.cobalt))
            Spacer(minLength: 0)
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: Radius.box).strokeBorder(.separator, lineWidth: 0.5))
        .padding(8)
    }
}
