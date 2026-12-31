import AppKit
import AutoGitCore
import SwiftUI

/// A list of names in one field, each saved name as a token: Return adds the typed text, Delete removes a name, and
/// each saves at once (SET-5).
struct TokenList: View {
    let title: String
    let placeholder: String
    let path: WritableKeyPath<ConfigFields, [String]>
    let add: (String, [String]) throws -> [String]
    let settings: SettingsModel
    /// `input` is the text that is not a name yet.
    let model: ListEditorModel
    var isDimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TokenField(list: self, items: settings.fields[keyPath: path], input: model.input)
            if let error = model.error { InvalidValueLine(text: error).fixedSize(horizontal: false, vertical: true) }
        }
    }

    func commit() {
        guard !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let input = model.input
        save { try add(input, $0) }
        if model.error == nil { model.input = "" }
    }

    func remove(_ names: Set<String>) { save { $0.filter { !names.contains($0) } } }

    /// `change` gets the list as it is saved now, so a page that is not up to date keeps a name added outside the app.
    private func save(_ change: ([String]) throws -> [String]) {
        do {
            try settings.save { $0[keyPath: path] = try change($0[keyPath: path]) }
            model.error = nil
        } catch {
            model.error = error.localizedDescription
        }
    }
}

/// A saved name in the field. Typed text stays a `String`, so the two never mix.
private final class Token: NSObject {
    @objc let name: String
    init(_ name: String) { self.name = name }
}

private struct TokenField: NSViewRepresentable {
    let list: TokenList
    // Read in the body of the list, so that a change of one updates the field.
    let items: [String], input: String

    func makeCoordinator() -> Coordinator { Coordinator(list) }

    func makeNSView(context: Context) -> NSTokenField {
        let field = Field()
        field.delegate = context.coordinator
        // A comma, a space or a pasted line makes no name: only Return does.
        field.tokenizingCharacterSet = CharacterSet()
        field.placeholderString = list.placeholder
        // VoiceOver reads the cell, not the field.
        field.cell?.setAccessibilityLabel(list.title)
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTokenField, context: Context) {
        context.coordinator.list = list
        field.textColor = list.isDimmed ? .secondaryLabelColor : .labelColor
        context.coordinator.show()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTokenField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let cell = field.cell else { return nil }
        return CGSize(width: width, height: cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height)
    }

    private final class Field: NSTokenField {
        /// Undo of the editor would bring back a token on the screen and not in the settings.
        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            (currentEditor() as? NSTextView)?.allowsUndo = false
            return became
        }
    }

    @MainActor final class Coordinator: NSObject, NSTokenFieldDelegate {
        var list: TokenList
        weak var field: NSTokenField?
        private var tokens: [Token] = []
        private var text = ""

        init(_ list: TokenList) { self.list = list }

        private var editor: NSTextView? { field?.currentEditor() as? NSTextView }

        /// Puts the saved names and the typed text in the field when it shows something else.
        func show() {
            let items = list.settings.fields[keyPath: list.path], input = list.model.input
            guard let field, editor?.hasMarkedText() != true, tokens.map(\.name) != items || text != input else { return }
            let fromEnd = editor.map { min($0.string.utf16.count - $0.selectedRange().upperBound, input.utf16.count) }
            (tokens, text) = (items.map(Token.init), input)
            field.objectValue = tokens as [Any] + (input.isEmpty ? [] : [input])
            field.invalidateIntrinsicContentSize()
            if let editor, let fromEnd { editor.setSelectedRange(NSRange(location: editor.string.utf16.count - fromEnd, length: 0)) }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field, let editor else { return }
            let left = (field.objectValue as? [Any] ?? []).compactMap { $0 as? Token }
            let gone = tokens.filter { token in !left.contains { $0 === token } }
            tokens = left
            text = editor.string.replacingOccurrences(of: "\u{FFFC}", with: "")
            if text != list.model.input { (list.model.input, list.model.error) = (text, nil) }
            if !gone.isEmpty { list.remove(Set(gone.map(\.name))) }
            field.invalidateIntrinsicContentSize()
            show()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline), #selector(NSResponder.insertNewlineIgnoringFieldEditor), #selector(NSResponder.insertLineBreak):
                list.commit()
                show()
                return true
            default: return false
            }
        }

        func tokenField(_ field: NSTokenField, styleForRepresentedObject object: Any) -> NSTokenField.TokenStyle { object is Token ? .rounded : .none }
        func tokenField(_ field: NSTokenField, displayStringForRepresentedObject object: Any) -> String? { (object as? Token)?.name ?? object as? String }
        /// None for a saved name, so a double click does not turn it into text.
        func tokenField(_ field: NSTokenField, editingStringForRepresentedObject object: Any) -> String? { object as? String }
        func tokenField(_ field: NSTokenField, representedObjectForEditing text: String) -> Any? { text }

        /// A name that is copied, cut or dragged is text where it lands.
        func tokenField(_ field: NSTokenField, writeRepresentedObjects objects: [Any], to pasteboard: NSPasteboard) -> Bool {
            pasteboard.clearContents()
            return pasteboard.setString(objects.compactMap { ($0 as? Token)?.name ?? $0 as? String }.joined(separator: ", "), forType: .string)
        }

        func tokenField(_ field: NSTokenField, readFrom pasteboard: NSPasteboard) -> [Any]? { pasteboard.string(forType: .string).map { [$0] } }
    }
}
