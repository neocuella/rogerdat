import AppKit
import SwiftUI

/// Where the console screen should draw the text, cursor and selection, in points from the field's
/// leading edge. Reported by the invisible field doing the editing, so clicks, drags, arrow keys and
/// scrolling all line up with what the screen shows.
struct LCDFieldState: Equatable {
    var focused = false
    /// Where the first character starts (negative once long text scrolls).
    var textX: CGFloat = 2
    var caretX: CGFloat = 2
    /// The selected stretch, if any.
    var selection: ClosedRange<CGFloat>?
    /// One character's width (the font is monospaced): the block cursor's width.
    var charWidth: CGFloat = 8
}

/// A borderless text field whose own drawing is invisible (text, caret and selection are clear); the
/// console screen draws them through the CRT shader using the positions it reports.
struct LCDTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var state: LCDFieldState
    var font: NSFont
    var onSubmit: () -> Void
    /// Esc while typing (the board uses it to go back to Dispatch).
    var onCancel: () -> Void = {}
    /// Arrow keys while the field is empty (the board moves between cards); return true if handled.
    var onArrow: (_ dx: Int, _ dy: Int) -> Bool = { _, _ in false }
    /// Bumping it puts the cursor in the field.
    var focusToken = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = ReportingTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = .clear
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        // Nearly transparent: everything it draws (including the field editor's own selection, which
        // turns gray when the window isn't key) stays hidden, while clicks and typing still land on it.
        field.alphaValue = 0.011
        field.stringValue = text
        field.onFocus = { [weak coordinator = context.coordinator] in coordinator?.focusChanged() }
        context.coordinator.field = field
        #if DEBUG
        // Debug: ROUNDTABLE_DEMO_CARET=<location>[,<length>] focuses the field with that selection, for screenshots.
        if let spec = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_CARET"] {
            let parts = spec.split(separator: ",").compactMap { Int($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                field.window?.makeFirstResponder(field)
                let editor = field.currentEditor() as? NSTextView
                let length = (field.stringValue as NSString).length
                let range = NSRange(location: min(parts.first ?? 0, length), length: parts.count > 1 ? parts[1] : 0)
                if range.location >= length { editor?.moveToEndOfDocument(nil) } else { editor?.setSelectedRange(range) }
            }
        }
        #endif
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if focusToken != context.coordinator.focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
        if field.stringValue != text {
            field.stringValue = text
            context.coordinator.report()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LCDTextField
        weak var field: NSTextField?
        var focusToken = 0
        private var observing = false

        init(_ parent: LCDTextField) { self.parent = parent }

        deinit { NotificationCenter.default.removeObserver(self) }

        @objc private func selectionChanged(_ note: Notification) {
            guard note.object as? NSTextView === editor else { return }
            report()
        }

        /// The field scrolled its text (long text, or the caret moved out of view).
        @objc private func scrolled(_ note: Notification) {
            guard let editor, note.object as? NSView === editor.superview else { return }
            report()
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field else { return }
            parent.text = field.stringValue
            report()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            case #selector(NSResponder.moveUp(_:)) where textView.string.isEmpty: _ = parent.onArrow(0, -1)
            case #selector(NSResponder.moveDown(_:)) where textView.string.isEmpty: _ = parent.onArrow(0, 1)
            case #selector(NSResponder.moveLeft(_:)) where textView.string.isEmpty: _ = parent.onArrow(-1, 0)
            case #selector(NSResponder.moveRight(_:)) where textView.string.isEmpty: _ = parent.onArrow(1, 0)
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ note: Notification) { report() }

        /// The field took or lost focus: hide the system caret and selection, follow selection changes.
        func focusChanged() {
            guard let editor = editor else { report(); return }
            editor.insertionPointColor = .clear
            editor.selectedTextAttributes = [.backgroundColor: NSColor.clear, .foregroundColor: NSColor.clear]
            if !observing {
                observing = true
                NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)),
                                                       name: NSTextView.didChangeSelectionNotification, object: nil)
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                       name: NSView.boundsDidChangeNotification, object: nil)
            }
            editor.superview?.postsBoundsChangedNotifications = true
            report()
        }

        /// The field editor, while this field is being edited.
        private var editor: NSTextView? {
            guard let field, let editor = field.currentEditor() as? NSTextView,
                  field.window?.firstResponder === editor else { return nil }
            return editor
        }

        /// Measures where things are now and hands it to the screen (after AppKit finishes scrolling).
        func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let field = self.field else { return }
                var state = self.parent.state
                state.charWidth = ("M" as NSString).size(withAttributes: [.font: self.parent.font]).width
                if let editor = self.editor {
                    state.focused = true
                    let range = editor.selectedRange()
                    state.textX = self.x(of: 0, in: editor, field: field) ?? state.textX
                    let start = self.x(of: range.location, in: editor, field: field) ?? state.caretX
                    state.caretX = start
                    if range.length > 0, let end = self.x(of: range.location + range.length, in: editor, field: field) {
                        state.selection = start...end
                    } else {
                        state.selection = nil
                    }
                } else {
                    state.focused = false
                    state.selection = nil
                    state.textX = 2
                }
                if state != self.parent.state { self.parent.state = state }
            }
        }

        /// A character position's x in the field, from the editor's text layout (exact even for
        /// characters scrolled out of view, unlike the screen-rect lookups that clip to the visible area).
        private func x(of index: Int, in editor: NSTextView, field: NSTextField) -> CGFloat? {
            guard let layout = editor.layoutManager, let container = editor.textContainer else { return nil }
            let length = (editor.string as NSString).length
            var x: CGFloat = 0
            if length > 0 {
                let char = NSRange(location: min(index, length - 1), length: 1)
                let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: char, actualCharacterRange: nil),
                                               in: container)
                x = index >= length ? rect.maxX : rect.minX
            }
            let point = editor.convert(NSPoint(x: x + editor.textContainerOrigin.x, y: 0), to: nil)
            return field.convert(point, from: nil).x
        }
    }
}

/// Tells its coordinator when it gains focus (AppKit has no delegate call for that).
private final class ReportingTextField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { DispatchQueue.main.async { self.onFocus?() } }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus?()
    }
}
