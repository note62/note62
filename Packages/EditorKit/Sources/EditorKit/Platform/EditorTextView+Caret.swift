#if canImport(AppKit)
import AppKit

/// The caret as tall as the font of the text next to it, not as tall as the whole line (the line height of the
/// editor is a minimum line height, so a line is higher than its font).
extension EditorTextView {
    /// Where the line with the caret is: its baseline and its whole rectangle, in the coordinates of the view.
    struct CaretLine {
        var baseline: CGFloat
        var bounds: NSRect
    }

    /// The font of the text the caret belongs to: the character after it at the start of a line, the one before
    /// it elsewhere; the typing attributes on an empty line.
    func caretFont() -> NSFont {
        let fallback = typingAttributes[.font] as? NSFont ?? font ?? .systemFont(ofSize: NSFont.systemFontSize)
        guard let storage = textStorage else { return fallback }
        let text = storage.string as NSString
        let location = min(selectedRange().location, text.length)
        func isBreak(_ index: Int) -> Bool {
            let unit = text.character(at: index)
            return unit == 10 || unit == 13
        }
        let index = location == 0 || isBreak(location - 1) ? location : location - 1
        guard index < text.length, !isBreak(index) else { return fallback }
        return storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? fallback
    }

    /// The line fragment of the caret from the layout, by the selection affinity at a soft wrap; `nil` before it is
    /// laid out (or on the empty last line).
    func caretLine() -> CaretLine? {
        guard let manager = textLayoutManager else { return nil }
        let offset = min(selectedRange().location, textStorage?.length ?? 0)
        guard let location = manager.location(manager.documentRange.location, offsetBy: offset),
            let fragment = manager.textLayoutFragment(for: location)
        else { return nil }
        let inside = manager.offset(from: fragment.rangeInElement.location, to: location)
        let lines = fragment.textLineFragments
        // At a soft wrap the offset ends one visual line and starts the next; the affinity says which one.
        let containing = lines.first { $0.characterRange.contains(inside) }
        let ending = lines.last { $0.characterRange.length > 0 && $0.characterRange.upperBound == inside }
        let line = selectionAffinity == .upstream ? ending ?? containing : containing ?? ending
        guard let line else { return nil }
        let origin = textContainerOrigin
        let frame = fragment.layoutFragmentFrame
        let bounds = line.typographicBounds.offsetBy(dx: origin.x + frame.minX, dy: origin.y + frame.minY)
        return CaretLine(baseline: bounds.minY + line.glyphOrigin.y, bounds: bounds)
    }

    /// The caret inside `rect` (the full line height AppKit would use): the height of the font, on the baseline.
    func caretRect(in rect: NSRect) -> NSRect {
        guard isFlipped else { return rect }
        let font = caretFont()
        let line = caretLine()
        // Without a laid out line the caret sits on the bottom of the rectangle (the extra room is above the text).
        let baseline = line?.baseline ?? rect.maxY + font.descender
        var top = baseline - font.ascender
        var bottom = baseline - font.descender
        if let bounds = line?.bounds {
            top = max(top, bounds.minY)
            bottom = min(bottom, bounds.maxY)
        }
        guard bottom > top else { return rect }
        return NSRect(x: rect.minX, y: top, width: rect.width, height: bottom - top)
    }

    /// `caret` cut to the vertical extent of `rect`: the area AppKit invalidates to erase the old caret.
    func clipped(_ caret: NSRect, to rect: NSRect) -> NSRect {
        let top = max(caret.minY, rect.minY)
        let bottom = min(caret.maxY, rect.maxY)
        return bottom > top ? NSRect(x: caret.minX, y: top, width: caret.width, height: bottom - top) : rect
    }

    // MARK: Insertion indicator

    /// Since macOS 14 a text view on TextKit 2 shows the caret as an `NSTextInsertionIndicator` subview that
    /// AppKit moves and sizes itself; `drawInsertionPoint` is then not called. The frame is shrunk every time
    /// AppKit sets it.
    func watchInsertionIndicator(_ subview: NSView) {
        guard subview is NSTextInsertionIndicator else { return }
        subview.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(insertionIndicatorFrameChanged(_:)), name: NSView.frameDidChangeNotification,
            object: subview)
        adjustInsertionIndicator()
    }

    func adjustInsertionIndicator() {
        for case let indicator as NSTextInsertionIndicator in subviews {
            let target = caretRect(in: indicator.frame)
            if target != indicator.frame { indicator.frame = target }
        }
    }

    @objc private func insertionIndicatorFrameChanged(_ notification: Notification) {
        adjustInsertionIndicator()
    }
}
#endif
