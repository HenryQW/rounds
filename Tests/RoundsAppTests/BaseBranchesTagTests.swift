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
            #expect(contrast(NSColor(BranchCell.emphasizedText), .selectedContentBackgroundColor) >= 4.5, "\(name.rawValue) accent selection")
            #expect(contrast(NSColor.labelColor, .unemphasizedSelectedContentBackgroundColor) >= 4.5, "\(name.rawValue) grey selection")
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

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"] != nil))
func renderBaseBranches() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ROUNDS_RENDER_DIR"]!)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let labels = ["staging": "merge-now"]
    func editor(selected: Bool) -> some View {
        let model = ListEditorModel()
        if selected { model.selection = ["staging"] }
        return ListEditor(title: "Base branches", help: "Merge only PRs into these branches.", placeholder: "Branch name",
                          items: ["dev", "develop", "staging"], model: model, add: { _, items in items }, save: { _ in },
                          columns: ListEditor.Columns(item: "Branch", detail: "Label") { base in
                              AnyView(BaseLabelCell(label: labels[base] ?? "", editing: false) {
                                  TextField("Label for \(base)", text: .constant(labels[base] ?? ""), prompt: Text("No label").foregroundStyle(.tertiary))
                                      .labelsHidden().textFieldStyle(.plain)
                              })
                          })
    }
    // An offscreen table draws only the grey selection of an inactive window, so the selected look is drawn on the accent too.
    let accentRow = HStack {
        BranchCell(name: "staging", selected: true).frame(maxWidth: .infinity, alignment: .leading)
        BaseLabelCell(label: "merge-now", editing: false) { TextField("Label", text: .constant("merge-now")).labelsHidden().textFieldStyle(.plain) }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8).frame(height: 24).background(Color(nsColor: .selectedContentBackgroundColor), in: .rect(cornerRadius: 6))
    .environment(\.backgroundProminence, .increased)
    for (name, dark, selected) in [("light", false, false), ("dark", true, false), ("selected", false, true), ("selected-dark", true, true)] {
        let content = Form {
            editor(selected: selected)
            if selected { Section { accentRow } }
        }
        .formStyle(.grouped)
        try render(content, dark: dark, to: dir.appending(path: "base-branches-\(name).png"))
    }
}

@MainActor private func render(_ content: some View, dark: Bool, to url: URL) throws {
    let view = NSHostingView(rootView: content.frame(width: 520, height: 340))
    view.frame = NSRect(x: 0, y: 0, width: 520, height: 340)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    // A table draws its rows in views of their own, which the draw of the root leaves out: draw each row over it.
    let context = try #require(NSGraphicsContext(bitmapImageRep: image))
    func rows(_ v: NSView) -> [NSTableRowView] { (v as? NSTableRowView).map { [$0] } ?? v.subviews.flatMap(rows) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    for row in rows(view) where !row.isHidden {
        var frame = row.convert(row.bounds, to: view)
        if view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
        if row.isSelected {
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
                frame.fill()
            }
        }
        for part in row.isSelected ? row.subviews.filter({ $0 is NSTableCellView }) : [row] {
            guard let bitmap = part.bitmapImageRepForCachingDisplay(in: part.bounds) else { continue }
            part.cacheDisplay(in: part.bounds, to: bitmap)
            var place = part.convert(part.bounds, to: view)
            if view.isFlipped { place.origin.y = view.bounds.height - place.maxY }
            bitmap.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    try #require(image.representation(using: .png, properties: [:])).write(to: url)
}
