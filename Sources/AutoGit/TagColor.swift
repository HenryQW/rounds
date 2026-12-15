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

    /// The colour of a branch symbol: the plain system yellow is 1.3:1 on a light row, this one 3:1 or more.
    var symbol: Color { Color.readable(nsColor, light: 0.55) }
}

/// A base branch in the Base branches table: the branch symbol in the tag colour of the branch, then its name.
struct BranchCell: View {
    let name: String
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Label {
            Text(name)
        } icon: {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(TagColor(name: name).symbol))
        }
    }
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
                    // Opaque, with the label colour and not the white of a selected row: white text on some accent
                    // colours (orange, yellow, green) is under 4.5:1.
                    HStack(spacing: 4) {
                        Circle().fill(Color(nsColor: tag)).frame(width: 8, height: 8)
                        Text(label).lineLimit(1)
                    }
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color(nsColor: tag).opacity(0.15), in: Capsule())
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
