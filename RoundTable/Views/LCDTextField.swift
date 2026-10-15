import AppKit
import SwiftUI

/// Where the console screen should draw the text, cursor and selection, in points from the typing
/// area's top-left corner (already scrolled). Reported by the invisible text view doing the editing, so
/// wrapping, clicks, drags, arrow keys and scrolling all line up with what the screen shows.
struct LCDFieldState: Equatable {
    struct Line: Equatable {
        var text: String
        var y: CGFloat
    }

    var focused = false
    /// The wrapped lines, as the text view laid them out.
    var lines: [Line] = []
    var caret: CGRect?
    /// The selected stretch, one rectangle per line it covers.
    var selection: [CGRect] = []
    /// Height of all the text (more than the visible area once it scrolls).
    var contentHeight: CGFloat = 0
    /// One character's width (the font is monospaced): the block cursor's width.
    var charWidth: CGFloat = 8
}

/// A multi-line text view whose own drawing is invisible (text, caret and selection are clear); the
/// console screen draws them through the CRT shader using the positions it reports. Return sends,
/// Shift-Return adds a line; past the visible lines it scrolls.
struct LCDTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var state: LCDFieldState
    var font: NSFont
    var lineHeight: CGFloat
    /// The screen grows to this many lines before it scrolls.
    var maxLines: Int
    var onSubmit: () -> Void
    /// Esc while typing (the board uses it to go back to Dispatch).
    var onCancel: () -> Void = {}
    /// Arrow keys while the field is empty (the board moves between cards); return true if handled.
    var onArrow: (_ dx: Int, _ dy: Int) -> Bool = { _, _ in false }
    /// Bumping it puts the cursor in the field.
    var focusToken = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        // Nearly transparent: everything it draws stays hidden, while clicks, typing and scrolling land on it.
        scroll.alphaValue = 0.011

        let view = ReportingTextView()
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFontPanel = false   // no font-panel syncing on every selection change
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.drawsBackground = false
        view.font = font
        view.textColor = .clear
        view.insertionPointColor = .clear
        view.selectedTextAttributes = [.backgroundColor: NSColor.clear, .foregroundColor: NSColor.clear]
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // Fixed line height, so the screen's lines and the view's lines are the same.
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        view.defaultParagraphStyle = paragraph
        view.typingAttributes = [.font: font, .foregroundColor: NSColor.clear, .paragraphStyle: paragraph]
        view.string = text
        view.delegate = context.coordinator
        view.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.report() }
        scroll.documentView = view

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        context.coordinator.view = view
        context.coordinator.scroll = scroll
        context.coordinator.report()
        #if DEBUG
        // Debug: ROUNDTABLE_DEMO_CARET=<location>[,<length>] focuses it with that selection, for screenshots.
        if let spec = ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_CARET"] {
            let parts = spec.split(separator: ",").compactMap { Int($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                view.window?.makeFirstResponder(view)
                let length = (view.string as NSString).length
                let start = min(parts.first ?? 0, length)
                let range = NSRange(location: start, length: min(parts.count > 1 ? parts[1] : 0, length - start))
                view.setSelectedRange(range)
                view.scrollRangeToVisible(NSRange(location: NSMaxRange(range), length: 0))
            }
        }
        #endif
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        if focusToken != context.coordinator.focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
        if view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.report()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LCDTextField
        weak var view: NSTextView?
        weak var scroll: NSScrollView?
        var focusToken = 0

        init(_ parent: LCDTextField) { self.parent = parent }

        deinit { NotificationCenter.default.removeObserver(self) }

        @objc func scrolled(_ note: Notification) { report() }

        func textDidChange(_ note: Notification) {
            guard let view else { return }
            parent.text = view.string
            report()
        }

        func textViewDidChangeSelection(_ note: Notification) { report() }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // Shift-Return: a new line. Return: send.
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
                parent.onSubmit()
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                return false
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            case #selector(NSResponder.moveUp(_:)) where textView.string.isEmpty: _ = parent.onArrow(0, -1)
            case #selector(NSResponder.moveDown(_:)) where textView.string.isEmpty: _ = parent.onArrow(0, 1)
            case #selector(NSResponder.moveLeft(_:)) where textView.string.isEmpty: _ = parent.onArrow(-1, 0)
            case #selector(NSResponder.moveRight(_:)) where textView.string.isEmpty: _ = parent.onArrow(1, 0)
            default: return false
            }
            return true
        }

        /// Measures the layout now and hands it to the screen (after AppKit finishes scrolling).
        func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.view, let layout = view.layoutManager,
                      let container = view.textContainer else { return }
                layout.ensureLayout(for: container)
                let font = self.parent.font, lineHeight = self.parent.lineHeight
                let extra = layout.extraLineFragmentRect
                let contentHeight = max(layout.usedRect(for: container).height, extra.maxY, lineHeight)
                // Until it's taller than the screen can grow, the screen is about to show it all: ignore the
                // view's momentary scroll to the cursor, or the lines would jump and slide back.
                let scrollY = contentHeight <= lineHeight * CGFloat(self.parent.maxLines) + 0.5
                    ? 0 : self.scroll?.contentView.bounds.origin.y ?? 0
                let string = view.string as NSString
                var state = LCDFieldState()
                state.charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
                state.focused = view.window?.firstResponder === view

                // Lines as laid out (wrapping included).
                let all = layout.glyphRange(for: container)
                layout.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, _ in
                    let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    let piece = string.substring(with: chars).trimmingCharacters(in: .newlines)
                    state.lines.append(.init(text: piece, y: rect.minY - scrollY))
                }
                state.contentHeight = contentHeight

                // Cursor and selection.
                let range = view.selectedRange()
                if range.length > 0 {
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container) { rect, _ in
                        // A run of whole lines comes back as one tall rectangle; the screen wants one per line.
                        var y = rect.minY
                        while y < rect.maxY - 1 {
                            state.selection.append(CGRect(x: rect.minX, y: y - scrollY, width: rect.width, height: lineHeight))
                            y += lineHeight
                        }
                    }
                } else {
                    state.caret = self.caretRect(at: range.location, string: string, layout: layout, container: container)
                        .map { $0.offsetBy(dx: 0, dy: -scrollY) }
                }
                if state != self.parent.state { self.parent.state = state }
            }
        }

        private func caretRect(at index: Int, string: NSString, layout: NSLayoutManager,
                               container: NSTextContainer) -> CGRect? {
            let lineHeight = parent.lineHeight
            if string.length == 0 { return CGRect(x: 0, y: 0, width: 1, height: lineHeight) }
            // After a final newline: the empty line below.
            if index >= string.length, string.character(at: string.length - 1) == 10 {
                let extra = layout.extraLineFragmentRect
                return CGRect(x: 0, y: extra.minY, width: 1, height: lineHeight)
            }
            let char = NSRange(location: min(index, string.length - 1), length: 1)
            let glyphs = layout.glyphRange(forCharacterRange: char, actualCharacterRange: nil)
            var line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let glyph = layout.boundingRect(forGlyphRange: glyphs, in: container)
            line.size.width = 1
            line.origin.x = index >= string.length ? glyph.maxX : glyph.minX
            return line
        }
    }
}

/// Tells its coordinator when it gains or loses focus (AppKit has no delegate call for that).
private final class ReportingTextView: NSTextView {
    var onFocusChange: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?() }
        return resigned
    }
}
