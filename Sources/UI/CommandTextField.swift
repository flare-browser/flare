import SwiftUI
import AppKit

/// A single-line AppKit text field for the command bar and find bar: reports typing, ↑/↓, ⏎ (with or without ⇧) and Esc,
/// and takes focus when `focusToken` changes. SwiftUI's TextField can't see those keys without a macro-backed @FocusState.
struct CommandTextField: NSViewRepresentable {
    let text: String
    let focusToken: Int
    /// An inline completion: drawn after the typed text inside the field and selected, so the typed text renders normally and
    /// the next key replaces the completion. `onChange` still reports only what was typed.
    var completion: String? = nil
    var placeholder: String
    var fontSize: CGFloat = 15
    var onChange: (String) -> Void
    var onMove: (Int) -> Void = { _ in }
    var onSubmit: (_ shift: Bool) -> Void
    var onCancel: () -> Void
    /// Tab: true when the key was used (e.g. completing a site-search keyword).
    var onTab: () -> Bool = { false }

    /// What the field holds while a completion is offered: the typed text, then the completion, which is selected so the next
    /// key replaces it. `selection` is in UTF-16 units, as AppKit counts.
    static func fieldContent(typed: String, completion: String?) -> (text: String, selection: NSRange) {
        let length = (typed as NSString).length
        guard let completion, !completion.isEmpty else { return (typed, NSRange(location: length, length: 0)) }
        return (typed + completion, NSRange(location: length, length: (completion as NSString).length))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CommandEntryField {
        let field = CommandEntryField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.cell?.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: CommandEntryField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.dismissed != text { coordinator.dismissed = nil }
        let content = Self.fieldContent(typed: text, completion: coordinator.dismissed == text ? nil : completion)
        if let editor = field.currentEditor() as? NSTextView {
            // Editing: the field editor holds the text, so the completion is placed there and selected.
            if editor.string != content.text { editor.string = content.text }
            if editor.selectedRange() != content.selection { editor.setSelectedRange(content.selection) }
        } else if field.stringValue != content.text { field.stringValue = content.text }
        if coordinator.lastToken != focusToken {
            coordinator.lastToken = focusToken
            field.requestFocus()
        }
    }

    static func dismantleNSView(_ field: CommandEntryField, coordinator: Coordinator) {
        field.cancelFocusRequest()
        field.delegate = nil
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandTextField
        var lastToken = -1
        /// The typed text whose completion Delete removed; it stays off until the text changes.
        var dismissed: String?

        init(_ parent: CommandTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.onSubmit(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            // Delete removes only the completion, leaving what was typed.
            case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
                guard parent.completion?.isEmpty == false, dismissed != parent.text else { return false }
                dismissed = parent.text
                parent.onChange(parent.text)
            // Right arrow or End accepts the completion: the field then holds it as typed.
            case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveToEndOfLine(_:)):
                if parent.completion?.isEmpty == false { parent.onChange(textView.string) }
                return false
            // Option-Tab reaches the field editor as insertTabIgnoringFieldEditor, which would type a tab character.
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertTabIgnoringFieldEditor(_:)): return parent.onTab()
            default: return false
            }
            return true
        }
    }
}

/// Focus can be requested before SwiftUI attaches the field to a window (notably during overlay transitions).
final class CommandEntryField: NSTextField {
    private var focusRequested = false
    func requestFocus() {
        focusRequested = true
        // An attached field must own the next event, not a later main-queue turn.
        takeRequestedFocus()
        if focusRequested { DispatchQueue.main.async { [weak self] in self?.takeRequestedFocus() } }
    }
    func cancelFocusRequest() { focusRequested = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, focusRequested {
            takeRequestedFocus()
            if focusRequested { DispatchQueue.main.async { [weak self] in self?.takeRequestedFocus() } }
        }
    }
    private func takeRequestedFocus() {
        guard focusRequested, let window else { return }
        guard window.makeFirstResponder(self) else { return }
        focusRequested = false
        selectText(nil)
    }
    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        guard let editor = currentEditor() as? NSTextView else { return }
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
    }
}
