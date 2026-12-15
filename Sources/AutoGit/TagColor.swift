import SwiftUI

/// The Finder tag colours. A name gets the same colour on each launch.
enum TagColor: Int, CaseIterable {
    case red, orange, yellow, green, blue, purple, gray

    // Not hashValue: Swift seeds it per process, so the colour would change at each launch.
    init(name: String) {
        self.init(rawValue: name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.allCases.count)!
    }

    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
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
                .foregroundStyle(prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(TagColor(name: name).color))
        }
    }
}

/// The label of a base branch: its field, and over the field a tag pill while the label is not edited. The field stays
/// in the view tree, so a click, Tab and VoiceOver reach it.
struct BaseLabelCell<Field: View>: View {
    let label: String
    let editing: Bool
    @ViewBuilder let field: Field
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let pill = !label.isEmpty && !editing, selected = prominence == .increased, tag = TagColor(name: label)
        field
            .foregroundStyle(pill ? AnyShapeStyle(.clear) : AnyShapeStyle(.foreground))
            .overlay(alignment: .leading) {
                if pill {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tag.color)
                            // Finder rings the dot on a selected row, so a blue dot shows on the blue accent.
                            .overlay { if selected { Circle().strokeBorder(.white, lineWidth: 1) } }
                            .frame(width: 8, height: 8)
                        Text(label).lineLimit(1)
                    }
                    .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.foreground))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(selected ? Color.white.opacity(0.2) : tag.color.opacity(0.15), in: Capsule())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
