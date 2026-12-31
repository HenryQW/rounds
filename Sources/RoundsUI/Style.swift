import AppKit
import SwiftUI

// The house scales and the few custom looks that Rounds and House Rules share (docs/auto-git/design.md: Surfaces; Type,
// symbols and numbers). Use these names, not new numbers. `scripts/check-style.sh` refuses a shadow, a custom font or
// colour, a heavy weight, tracking and a corner radius that is not in `Radius`.

/// Custom gaps and padding, on a 4 pt base. Inside system controls and forms, keep the system spacing.
public enum Space {
    public static let xxs: CGFloat = 4, xs: CGFloat = 8, sm: CGFloat = 12, md: CGFloat = 16, lg: CGFloat = 24, xl: CGFloat = 32
}

/// Corner radii of custom shapes. System controls keep their own. No pill shapes.
public enum Radius {
    public static let chip: CGFloat = 4, row: CGFloat = 6, box: CGFloat = 8, card: CGFloat = 12
}

/// Fills as a part of the primary colour, so they work in both appearances.
public enum Fill {
    public static let lifted = 0.04, hover = 0.08
}

/// The age at the end of a row: one format for a session row and for a pull request in every House Rules list (spec
/// 5.2, LST-2), so a list that mixes both reads as one list.
public enum RowAge {
    /// "25 min ago", "6 hr ago", "1 day ago", in the user's locale. A time can be a few ms ahead of this clock (a hook
    /// time), so the newest age is 1 second: never "in 0 sec".
    public static func text(_ date: Date, now: Date = .now, locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.AnchoredRelativeFormatStyle(anchor: min(date, now.addingTimeInterval(-1)), presentation: .numeric,
                                                     unitsStyle: .narrow)
        style.locale = locale
        return style.format(now)
    }
}

extension View {
    /// The grey hover fill of a custom row or button. Hover is never the accent: the accent is the selection.
    public func hoverFill(_ hovered: Bool, radius: CGFloat = Radius.row) -> some View {
        background(Color.primary.opacity(hovered ? Fill.hover : 0), in: .rect(cornerRadius: radius))
    }

    /// The fill of a row that can be selected: the accent in an active window, else grey, with the text on it.
    public func rowFill(selected: Bool, hovered: Bool, active: Bool) -> some View {
        foregroundStyle(selected && active ? .white : .primary)
            .environment(\.backgroundProminence, selected && active ? .increased : .standard)
            .background(selected ? AnyShapeStyle(Color(nsColor: active ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor))
                        // No hover fill in a window that is not active: it would look like the grey selection.
                        : AnyShapeStyle(Color.primary.opacity(hovered && active ? Fill.hover : 0)),
                        in: .rect(cornerRadius: Radius.row))
    }

    /// A box one level above the window background: a small step of fill and a hairline, no shadow.
    public func lifted(radius: CGFloat = Radius.box) -> some View {
        background(Color.primary.opacity(Fill.lifted), in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.separator, lineWidth: 0.5))
    }

    /// A group of rows on a page: a small step of fill, with no hairline round it and no shadow.
    public func card() -> some View { background(Color.primary.opacity(Fill.lifted), in: .rect(cornerRadius: Radius.card)) }

    /// A section label: small and tracked, because it is taxonomy and not a title.
    public func sectionLabel(_ color: some ShapeStyle = .secondary) -> some View {
        font(.caption.weight(.semibold)).tracking(0.4).foregroundStyle(color) // style-ok: the one tracked text
    }
}

extension Color {
    /// A system colour for small text on its own 15 % fill: 40 % toward black in light appearance and 20 % toward
    /// white in dark appearance by default. The base colour respects Increase Contrast.
    public static func readable(_ base: NSColor, light lightStep: CGFloat = 0.40, dark darkStep: CGFloat = 0.20) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance { resolved = base.usingColorSpace(.sRGB) ?? base }
            let light = appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
            return resolved.blended(withFraction: light ? lightStep : darkStep, of: light ? .black : .white) ?? resolved
        })
    }

    /// The grey text of a list at 4.5:1 or more. The secondary colour of the system is 3.9:1 on white.
    public static let quiet = Color.readable(.secondaryLabelColor, light: 0.18, dark: 0.1)

    /// A role colour for small text on the page: 4.5:1 or more, also on the hover fill (`PRColorTests`). Orange has
    /// just enough black for that and yellow has more, so the two do not look alike.
    public static func stateText(_ base: NSColor) -> Color {
        switch base {
        case .secondaryLabelColor: .quiet
        case .systemYellow: .readable(base, light: 0.66, dark: 0.10)
        case .systemOrange: .readable(base, light: 0.43)
        case .systemGreen: .readable(base, light: 0.44)
        default: .readable(base)
        }
    }

    /// The glyph on `tile(_:)`. Yellow is too light for a white glyph.
    public static func glyph(_ base: NSColor) -> Color { base == .systemYellow ? Color(nsColor: .black) : .white }

    /// The fill of a tile with a glyph: the system colour, darker where a white glyph would be under 3:1.
    public static func tile(_ base: NSColor) -> Color {
        let step: CGFloat = switch base {
        case .systemGreen: 0.23
        case .systemOrange: 0.18
        case .systemGray, .systemYellow: 0.12
        default: 0
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance { resolved = base.usingColorSpace(.sRGB) ?? base }
            return resolved.blended(withFraction: step, of: .black) ?? resolved
        })
    }
}
