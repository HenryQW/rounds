import AppKit
import AutoGitCore
import RoundsUI
import SwiftUI

/// A list of names in one field, each saved name as a token with a cross: Return adds the typed text, the cross or Delete
/// removes a name, and each saves at once (SET-5).
struct TokenList: View {
    let title: String
    let placeholder: String
    let path: WritableKeyPath<ConfigFields, [String]>
    let add: (String, [String]) throws -> [String]
    let settings: SettingsModel
    let model: ListEditorModel
    var isDimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TokenField(list: self, items: settings.fields[keyPath: path], input: model.input)
            if let error = model.error { NoteLine(error, .failed) }
        }
    }

    func commit() {
        guard !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let input = model.input
        save { try add(input, $0) }
        if model.error == nil { type("") }
    }

    func remove(_ names: Set<String>) {
        save { $0.filter { !names.contains($0) } }
        if !model.input.isEmpty { startUndoGroup() }
        undoClearsText()
    }

    /// Undo of the typed text stays the older one, so the first Undo brings back the name.
    func remove(_ name: String, nth: Int) {
        startUndoGroup()
        save { names in
            var names = names
            if let i = names.indices.filter({ names[$0] == name }).dropFirst(nth).first { names.remove(at: i) }
            return names
        }
    }

    func type(_ text: String) {
        guard text != model.input else { return }
        (model.input, model.error) = (text, nil)
        undoClearsText()
    }

    /// One Undo takes back all of an event, so typed text and a removed name each get a group of their own.
    private func startUndoGroup() {
        guard let undo = settings.undoManager, undo.groupingLevel > 0 else { return }
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
    }

    /// Registered again on each change, so that Undo takes back typed text before an earlier saved name.
    private func undoClearsText() {
        guard let undo = settings.undoManager else { return }
        undo.removeAllActions(withTarget: model)
        guard !model.input.isEmpty else { return }
        undo.registerUndo(withTarget: model) { ($0.input, $0.error) = ("", nil) }
    }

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

/// Drawn over the empty end of the token.
private final class Cross: NSButton {
    let name: String, nth: Int

    init(_ name: String, nth: Int, _ coordinator: TokenField.Coordinator) {
        (self.name, self.nth) = (name, nth)
        super.init(frame: .zero)
        (target, action) = (coordinator, #selector(TokenField.Coordinator.remove))
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .secondaryLabelColor
        refusesFirstResponder = true
        toolTip = "Remove \(name)"
        // VoiceOver reads the cell, not the button.
        cell?.setAccessibilityLabel(toolTip)
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        // After a removal the next name comes under the pointer.
        if event.clickCount == 1 { super.mouseDown(with: event) }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// What the field shows. A token is one U+FFFC character of its string.
@MainActor private struct Content {
    let names: [String]
    private(set) var letters: [UInt16] = []
    /// What is before each place of the caret: this name, or this many letters.
    private(set) var before: [(name: String?, letters: Int)] = [(nil, 0)]
    private let string: String
    private static let mark = "\u{FFFC}"

    init(_ field: NSTokenField, _ editor: NSTextView?) {
        names = (field.objectValue as? [Any] ?? []).compactMap { ($0 as? Token)?.name }
        string = editor?.string ?? field.attributedStringValue.string
        var name = 0, splits = false
        for unit in string.utf16 {
            if unit == Self.mark.utf16.first {
                // Pasted text can hold the character of a token.
                before.append((name < names.count ? names[name] : nil, 0))
                (name, splits) = (name + 1, !letters.isEmpty)
            } else {
                if splits { letters += " ".utf16 }
                splits = false
                letters.append(unit)
                before.append((nil, letters.count))
            }
        }
    }

    var text: String { String(decoding: letters, as: UTF16.self) }

    func shows(_ items: [String], _ input: String) -> Bool {
        names == items && string == String(repeating: Self.mark, count: items.count) + input
    }

    func place(of cross: Cross) -> Int? {
        before.indices.filter { before[$0].name == cross.name }.dropFirst(cross.nth).first.map { $0 - 1 }
    }

    /// The names in `range`, and the text that is not in it.
    func cut(_ range: NSRange) -> (names: Set<String>, text: String) {
        let places = before[range.lowerBound + 1..<range.upperBound + 1]
        let gone = Set(places.map(\.letters))
        let left = letters.indices.filter { !gone.contains($0 + 1) }.map { letters[$0] }
        return (Set(places.compactMap(\.name)), String(decoding: left, as: UTF16.self))
    }
}

private struct TokenField: NSViewRepresentable {
    let list: TokenList
    // Read in the body of the list, so that a change of one updates the field.
    let items: [String], input: String

    func makeCoordinator() -> Coordinator { Coordinator(list) }

    func makeNSView(context: Context) -> NSTokenField {
        let field = Field()
        field.delegate = context.coordinator
        field.tokenizingCharacterSet = CharacterSet()
        field.placeholderString = list.placeholder
        // VoiceOver reads the cell, not the field.
        field.cell?.setAccessibilityLabel(list.title)
        context.coordinator.field = field
        // To the field, Edit > Delete looks like any other edit. This notification comes before its action.
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.menuWillSend), name: NSMenu.willSendActionNotification, object: nil)
        return field
    }

    func updateNSView(_ field: NSTokenField, context: Context) {
        context.coordinator.list = list
        // SwiftUI sets it only after this update.
        field.isEnabled = context.environment.isEnabled
        field.textColor = list.isDimmed ? .secondaryLabelColor : .labelColor
        context.coordinator.show()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTokenField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let cell = field.cell else { return nil }
        // 1 pt more, because the tokens are 1 pt lower than the text: the space over the first line and under the last one is the same.
        return CGSize(width: width, height: cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height + 1)
    }

    final class Field: NSTokenField, @preconcurrency NSTextStorageDelegate {
        private var crosses: [Cross] = []

        /// A token is 1 pt lower than its line of text, so this gives the 6 pt that the system has between two tokens.
        private static let lines = {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 5
            return style
        }()

        private static func space(_ text: NSMutableAttributedString, _ range: NSRange) { text.addAttribute(.paragraphStyle, value: lines, range: range) }

        /// The editor makes its text new after many edits, and then the space between the lines goes. Only the range of the edit: a
        /// change outside it moves the caret.
        func textStorage(_ text: NSTextStorage, willProcessEditing: NSTextStorageEditActions, range: NSRange, changeInLength: Int) { Self.space(text, range) }

        func showCrosses(_ names: [String], _ coordinator: Coordinator) {
            needsLayout = true
            guard names != crosses.map(\.name) else { return }
            crosses.forEach { $0.removeFromSuperview() }
            var count: [String: Int] = [:]
            crosses = names.map { name in
                defer { count[name, default: 0] += 1 }
                return Cross(name, nth: count[name, default: 0], coordinator)
            }
        }

        override class var cellClass: AnyClass? { get { Cell.self } set {} }

        /// SwiftUI writes over the actions that are set on the cell.
        private final class Cell: NSTokenFieldCell {
            /// The cell draws and measures this text. It drops a style that is set from outside.
            override var attributedStringValue: NSAttributedString {
                get {
                    let text = NSMutableAttributedString(attributedString: super.attributedStringValue)
                    Field.space(text, NSRange(location: 0, length: text.length))
                    return text
                }
                set { super.attributedStringValue = newValue }
            }

            override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
                (super.accessibilityCustomActions() ?? []) + ((controlView as? Field)?.crosses ?? []).map { cross in
                    NSAccessibilityCustomAction(name: "Remove \(cross.name)") { cross.sendAction(cross.action, to: cross.target) }
                }
            }
        }

        override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []) + NSAccessibility.unignoredChildren(from: crosses.filter { !$0.isHidden }) }

        override func layout() {
            super.layout()
            guard !crosses.isEmpty else { return }
            // The editor comes in above them. An add asks for a layout again, so only when it is necessary.
            if Array(subviews.suffix(crosses.count)) != crosses { crosses.forEach { addSubview($0) } }
            let editor = currentEditor() as? NSTextView, content = Content(self, editor), place = editor.map(places) ?? placesAtRest()
            for cross in crosses {
                let character = content.place(of: cross)
                cross.isHidden = character == nil
                guard let character else { continue }
                let token = place(character)
                cross.frame = NSRect(x: token.maxX - 18, y: token.minY, width: 18, height: token.height)
            }
        }

        private func places(_ editor: NSTextView) -> (Int) -> NSRect {
            { [self] character in
                let onScreen = editor.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil)
                return window.map { convert($0.convertFromScreen(onScreen), from: nil) } ?? .zero
            }
        }

        /// The cell does not tell where it draws a token, so this does the same text layout.
        private func placesAtRest() -> (Int) -> NSRect {
            let title = cell?.titleRect(forBounds: bounds) ?? bounds
            let storage = NSTextStorage(attributedString: attributedStringValue), manager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: title.width, height: 10_000))
            container.lineFragmentPadding = 2
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            let line = font.map(manager.defaultLineHeight)
            return { character in
                // The manager does not keep its storage.
                withExtendedLifetime(storage) {
                    var place = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil), in: container)
                        .offsetBy(dx: title.minX, dy: title.minY)
                    // With no space to the next line, as the editor gives it.
                    if let line { place.size.height = min(place.height, line) }
                    return place
                }
            }
        }

        /// Undo of the editor would bring back a token on the screen and not in the settings.
        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if let editor = currentEditor() as? NSTextView, let coordinator = delegate as? Coordinator {
                editor.allowsUndo = false
                if let text = editor.textStorage {
                    text.delegate = self
                    text.edited(.editedAttributes, range: NSRange(location: 0, length: text.length), changeInLength: 0)
                }
                // An input method that is cancelled tells only this.
                let center = NotificationCenter.default, name = NSTextView.didChangeSelectionNotification
                center.removeObserver(coordinator, name: name, object: nil)
                center.addObserver(coordinator, selector: #selector(Coordinator.editorChanged), name: name, object: editor)
                coordinator.editorChanged()
            }
            return became
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            // The window has one editor for all its token fields.
            if let text = (notification.object as? NSTextView)?.textStorage, text.delegate === self, currentEditor() == nil { text.delegate = nil }
            (delegate as? Coordinator)?.editingEnded()
        }
    }

    /// AppKit takes a token out of the field for many reasons. Only a delete or a Cut of a name removes the saved one; after
    /// any other change `show` puts the saved names back.
    @MainActor final class Coordinator: NSObject, NSTokenFieldDelegate {
        var list: TokenList
        weak var field: Field?
        private var shown: (names: [String], text: String)?
        private var shownSelection = NSRange()
        /// AppKit cuts with a copy and then a delete. This is the text that the delete leaves; a copy alone ends with its event.
        private var cut: (names: Set<String>, text: String)?
        /// The change count of the drag pasteboard with a name of this field.
        private var dragged: Int?
        /// AppKit deletes what was dragged also when the field refuses the drop.
        private var isRefusing = false

        init(_ list: TokenList) { self.list = list }

        private var editor: NSTextView? { field?.currentEditor() as? NSTextView }

        func show() {
            let items = list.settings.fields[keyPath: list.path], input = list.model.input
            guard let field, editor?.hasMarkedText() != true else { return }
            let content = editor.map { Content(field, $0) }
            if !(content?.shows(items, input) ?? shown.map { $0 == (items, input) } ?? false) {
                let selection = editor.flatMap { editor in content.map { self.selection($0, editor.selectedRange(), items, input) } }
                field.objectValue = items.map(Token.init) as [Any] + (input.isEmpty ? [] : [input])
                field.invalidateIntrinsicContentSize()
                if let selection { editor?.setSelectedRange(selection) }
            }
            shown = (items, input)
            if let editor { shownSelection = editor.selectedRange() }
            field.showCrosses(field.isEnabled ? items : [], self)
        }

        @objc func remove(_ cross: Cross) {
            guard let field else { return }
            if let editor {
                if editor.hasMarkedText() {
                    editor.inputContext?.discardMarkedText()
                    editor.unmarkText()
                }
                let content = Content(field, editor)
                list.type(content.text)
                // A rebuild in `show` can lose the caret, and the editor drops a selection that starts at this name.
                if let character = content.place(of: cross) {
                    let now = editor.selectedRange(), ends = [now.lowerBound, now.upperBound].map { $0 > character ? $0 - 1 : $0 }
                    editor.textStorage?.deleteCharacters(in: NSRange(location: character, length: 1))
                    editor.setSelectedRange(NSRange(location: ends[0], length: ends[1] - ends[0]))
                    field.invalidateIntrinsicContentSize()
                }
            }
            list.remove(cross.name, nth: cross.nth)
            show()
        }

        /// Where the user was, in the rebuilt field. When that place is gone it is the end, never the start, because
        /// Forward Delete there removes the first name.
        private func selection(_ content: Content, _ now: NSRange, _ items: [String], _ input: String) -> NSRange {
            let letters = content.before[now.upperBound].letters, old = shown?.names ?? []
            let isCaret = shownSelection.length == 0, first = isCaret ? shownSelection.location - 1 : shownSelection.location
            // In the typed text. The start of an empty list is also its end.
            if letters > 0 || first >= old.count || old.isEmpty { return NSRange(location: items.count + min(letters, input.utf16.count), length: 0) }
            guard first >= 0 else { return NSRange() }
            let names = old[first..<min(shownSelection.upperBound, old.count)]
            // A list from outside can have a name two times.
            guard let at = items.ranges(of: names).min(by: { abs($0.lowerBound - first) < abs($1.lowerBound - first) }) else {
                return NSRange(location: items.count + input.utf16.count, length: 0)
            }
            return NSRange(location: isCaret ? at.upperBound : at.lowerBound, length: isCaret ? 0 : at.count)
        }

        func editingEnded() {
            shown = nil
            show()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field, let editor, !isRefusing else { return }
            let now = Content(field, editor)
            list.type(now.text)
            if let cut, cut.text == now.text {
                shownSelection.length = 0
                list.remove(cut.names)
            }
            cut = nil
            field.invalidateIntrinsicContentSize()
            editorChanged()
        }

        /// One edit of AppKit can have more than one change, so this waits for the end of the event.
        @objc func editorChanged() {
            // Typed text and an edit that is refused move the tokens.
            field?.needsLayout = true
            if let field, let editor, let shown, Content(field, editor).shows(shown.names, shown.text) { shownSelection = editor.selectedRange() }
            afterThisEvent { [self] in
                guard let field, let editor, !editor.hasMarkedText(), !isRefusing else { return }
                list.type(Content(field, editor).text)
                show()
            }
        }

        private func afterThisEvent(_ run: @escaping @MainActor () -> Void) { RunLoop.main.perform { MainActor.assumeIsolated(run) } }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline), #selector(NSResponder.insertNewlineIgnoringFieldEditor), #selector(NSResponder.insertLineBreak):
                list.commit()
                show()
                return true
            case #selector(NSResponder.deleteBackward), #selector(NSResponder.deleteForward):
                var range = textView.selectedRange()
                if range.length == 0 {
                    if command == #selector(NSResponder.deleteBackward) { range.location -= 1 }
                    range.length = 1
                }
                return delete(range)
            default: return false
            }
        }

        @objc func menuWillSend(_ notification: Notification) {
            guard (notification.userInfo?["MenuItem"] as? NSMenuItem)?.action == #selector(NSText.delete(_:)),
                  let editor, editor.window?.isKeyWindow == true else { return }
            // With the names gone, the action of AppKit finds a caret and does nothing.
            _ = delete(editor.selectedRange())
        }

        private func delete(_ range: NSRange) -> Bool {
            guard let field, let editor, !editor.hasMarkedText(), range.location >= 0, range.upperBound <= editor.string.utf16.count else { return false }
            let (names, text) = Content(field, editor).cut(range)
            guard !names.isEmpty else { return false }
            // With its name gone, `show` would send the caret to the end.
            editor.setSelectedRange(NSRange(location: range.location, length: 0))
            // The text first, so that one Undo brings back the names.
            list.type(text)
            list.remove(names)
            show()
            return true
        }

        func tokenField(_ field: NSTokenField, styleForRepresentedObject object: Any) -> NSTokenField.TokenStyle { object is Token ? .rounded : .none }
        func tokenField(_ field: NSTokenField, displayStringForRepresentedObject object: Any) -> String? { (object as? Token)?.name ?? object as? String }
        /// None for a saved name, so a double click does not turn it into text.
        func tokenField(_ field: NSTokenField, editingStringForRepresentedObject object: Any) -> String? { object as? String }
        func tokenField(_ field: NSTokenField, representedObjectForEditing text: String) -> Any? { text }

        func tokenField(_ field: NSTokenField, writeRepresentedObjects objects: [Any], to pasteboard: NSPasteboard) -> Bool {
            pasteboard.clearContents()
            if let editor {
                let (names, text) = Content(field, editor).cut(editor.selectedRange())
                if pasteboard.name == .drag {
                    dragged = names.isEmpty ? nil : pasteboard.changeCount
                } else if !names.isEmpty {
                    cut = (names, text)
                    afterThisEvent { self.cut = nil }
                }
            }
            return pasteboard.setString(objects.compactMap { ($0 as? Token)?.name ?? $0 as? String }.joined(separator: ", "), forType: .string)
        }

        func tokenField(_ field: NSTokenField, readFrom pasteboard: NSPasteboard) -> [Any]? {
            // A name that is dropped in its own field would become typed text.
            if pasteboard.name == .drag, pasteboard.changeCount == dragged {
                isRefusing = true
                afterThisEvent { [self] in
                    isRefusing = false
                    show()
                }
                return nil
            }
            return pasteboard.string(forType: .string).map { [$0] }
        }
    }
}
