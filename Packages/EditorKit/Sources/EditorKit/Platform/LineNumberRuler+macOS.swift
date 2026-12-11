#if canImport(AppKit)
import AppKit

/// The gutter of the editor: the number of every logical line, right-aligned against the text (docs/03, docs/09).
///
/// A paragraph is one layout fragment of TextKit 2 whatever the number of its wrapped lines, so a number is drawn
/// once per fragment, next to its first line, and only for the fragments in view: the cost does not grow with the
/// size of the note. The line of a fragment comes from a `LineIndex` that follows the edits of the text.
final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?
    private var index = LineIndex()
    private var style: EditorStyle
    private var digits = 0

    /// The space left of the numbers and between the numbers and the text.
    private static let leading: CGFloat = 14
    private static let trailing: CGFloat = 10

    init(scrollView: NSScrollView, textView: NSTextView, style: EditorStyle) {
        self.textView = textView
        self.style = style
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        rebuild()
        observe(scrollView: scrollView, textView: textView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    // MARK: Following the text

    private func observe(scrollView: NSScrollView, textView: NSTextView) {
        let center = NotificationCenter.default
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        center.addObserver(
            self, selector: #selector(viewDidScroll), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(
            self, selector: #selector(viewDidScroll), name: NSView.frameDidChangeNotification, object: textView)
        // Delivered while the edit is processed, so the index sees the text as the edit left it.
        if let storage = textView.textStorage {
            center.addObserver(
                self, selector: #selector(storageDidProcessEditing(_:)),
                name: NSTextStorage.didProcessEditingNotification,
                object: storage)
        }
    }

    @objc private func viewDidScroll() { needsDisplay = true }

    @objc private func storageDidProcessEditing(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage else { return }
        textDidChange(storage)
    }

    private func textDidChange(_ storage: NSTextStorage) {
        guard storage.editedMask.contains(.editedCharacters) else { return }
        let edited = storage.editedRange
        let old = NSRange(location: edited.location, length: edited.length - storage.changeInLength)
        let text = storage.string as NSString
        if old.length >= 0, NSMaxRange(old) <= index.length, index.length + storage.changeInLength == text.length {
            index.replace(old, with: text.substring(with: edited) as NSString)
        } else {
            index = LineIndex(text)
        }
        updateThickness()
        needsDisplay = true
    }

    /// Reads the whole text again (the text of the editor was replaced).
    private func rebuild() {
        index = LineIndex((textView?.string ?? "") as NSString)
        updateThickness()
    }

    /// The selection moved: the number of the caret line is the stronger one.
    func selectionDidChange() { needsDisplay = true }

    func update(style: EditorStyle) {
        self.style = style
        digits = 0
        updateThickness()
        needsDisplay = true
    }

    // MARK: Size

    private var numberFont: NSFont {
        let size = max(9, (style.fontSize * 0.82).rounded())
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }

    private func updateThickness() {
        let needed = max(2, String(index.count).count)
        guard needed != digits else { return }
        digits = needed
        let width = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        ruleThickness = ceil(CGFloat(needed) * width) + Self.leading + Self.trailing
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // A snapshot of the window asks with a rectangle of the whole window: stay inside the gutter.
        let area = dirtyRect.intersection(bounds)
        guard !area.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        area.clip()
        super.draw(area)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        // Only the gutter itself: a snapshot of the window asks with a rectangle of the whole window.
        let area = rect.intersection(bounds)
        guard !area.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        area.clip()
        style.backgroundColor.setFill()
        area.fill()
        guard let textView, let manager = textView.textLayoutManager,
            let content = manager.textContentManager
        else { return }
        let caretLine = index.line(at: textView.selectedRange().location)
        let regular = attributes(current: false)
        let strong = attributes(current: true)
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect
        var drawn = false

        func draw(line: Int, baseline: CGFloat) {
            let label = String(line + 1) as NSString
            let attrs = line == caretLine ? strong : regular
            let font = attrs[.font] as? NSFont ?? numberFont
            let width = label.size(withAttributes: attrs).width
            let point = convert(NSPoint(x: 0, y: baseline + origin.y), from: textView)
            label.draw(
                at: NSPoint(x: bounds.width - Self.trailing - width, y: point.y - font.ascender), withAttributes: attrs)
            drawn = true
        }

        // Start at the fragment at the top of what is in view; ensuresLayout lays out only what is walked over.
        let top = NSPoint(x: 0, y: max(0, visible.minY - origin.y))
        let start = manager.textLayoutFragment(for: top)?.rangeInElement.location ?? content.documentRange.location
        manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY + origin.y > visible.maxY { return false }
            guard let first = fragment.textLineFragments.first else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let baseline = frame.minY + first.typographicBounds.minY + first.glyphOrigin.y
            draw(line: index.line(at: offset), baseline: baseline)
            return true
        }
        // An empty text has no fragment yet: it still has line 1.
        if !drawn, index.length == 0 { draw(line: 0, baseline: textView.font?.ascender ?? 12) }
    }

    private func attributes(current: Bool) -> [NSAttributedString.Key: Any] {
        let font =
            current ? NSFont.monospacedDigitSystemFont(ofSize: numberFont.pointSize, weight: .medium) : numberFont
        let color = style.tokens[current ? .gutterCurrent : .gutterFG].platformColor
        return [.font: font, .foregroundColor: color]
    }
}
#endif
