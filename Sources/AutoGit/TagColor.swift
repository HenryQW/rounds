import RoundsUI
import SwiftUI

/// The Finder tag colours. A name gets the same colour on each launch.
enum TagColor: Int, CaseIterable {
    case red, orange, yellow, green, blue, purple, gray

    // Not hashValue: Swift seeds it per process, so the colour would change at each launch.
    init(name: String) {
        self.init(rawValue: name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.allCases.count)!
    }

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    var branchText: Color { Color.readable(nsColor, light: 0.62, dark: 0.42) }
}

/// The label of a base branch: its field, and over the field a tag pill while the label is not edited. The field stays
/// in the view tree, so a click, Tab and VoiceOver reach it.
struct BaseLabelCell<Field: View>: View {
    let label: String
    let editing: Bool
    @ViewBuilder let field: Field

    var body: some View {
        let pill = !label.isEmpty && !editing, tag = TagColor(name: label).nsColor
        field
            .foregroundStyle(pill ? AnyShapeStyle(.clear) : AnyShapeStyle(.foreground))
            .overlay(alignment: .leading) {
                if pill {
                    HStack(spacing: 4) {
                        Circle().fill(Color(nsColor: tag)).frame(width: 8, height: 8)
                        Text(label).lineLimit(1)
                    }
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color(nsColor: tag).opacity(0.15), in: Capsule())
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    // The inset of the text in the border of the field.
                    .padding(.horizontal, 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
