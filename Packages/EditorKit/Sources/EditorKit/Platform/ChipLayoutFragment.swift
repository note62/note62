#if canImport(AppKit) || canImport(UIKit)
import CoreGraphics
import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What the layout fragments need to know about the editor: the selection (a chip is shown as text while
/// the caret is in it) and the look.
@MainActor
final class EditorChrome {
    var selection = NSRange(location: 0, length: 0)
    var style: EditorStyle

    init(style: EditorStyle) {
        self.style = style
    }

    /// The heading of a habit record is shown as text while the caret is on its line.
    func isLineRevealed(_ line: NSRange, endsWithNewline: Bool) -> Bool {
        if selection.length > 0 { return NSIntersectionRange(selection, line).length > 0 }
        let end = NSMaxRange(line)
        guard selection.location >= line.location else { return false }
        return selection.location < end || (selection.location == end && !endsWithNewline)
    }

    /// A chip is shown as text while the caret is inside it or the selection overlaps it.
    func isRevealed(_ range: NSRange) -> Bool {
        if selection.length > 0 { return NSIntersectionRange(selection, range).length > 0 }
        return selection.location > range.location && selection.location < range.location + range.length
    }
}

/// Draws chips (`@date`, `#tag`, badges) behind the text. The text of the
/// document is never replaced; a chip is only another way to draw the same characters.
final class ChipLayoutFragment: NSTextLayoutFragment {
    // The chrome is read on the main thread during drawing, as everything else of the text view.
    nonisolated(unsafe) weak var chrome: EditorChrome?

    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds.insetBy(dx: -6, dy: -3)
        if let rightToLeft = tableHintSide {
            // the hint is after the end of its line: on the left of a line written right to left
            if rightToLeft { bounds.origin.x -= 400 }
            bounds.size.width += 400
        }
        return bounds
    }

    private var elementStart: Int {
        guard let manager = textLayoutManager, let start = textElement?.elementRange?.location else { return 0 }
        return manager.offset(from: manager.documentRange.location, to: start)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        // Drawing happens on the main thread; the style and the selection live there.
        nonisolated(unsafe) let target = self
        nonisolated(unsafe) let canvas = context
        let words = MainActor.assumeIsolated { () -> [DrawnWord] in
            target.drawChips(at: point, in: canvas)
            target.drawTableHints(at: point, in: canvas)
            return target.recordWords(at: point) + target.overdueWords(at: point)
        }
        guard !words.isEmpty else { return super.draw(at: point, in: context) }
        // These characters are left out of the drawing and the word is drawn in their place.
        context.saveGState()
        context.addRect(context.boundingBoxOfClipPath)
        for word in words { context.addRect(word.rect) }
        context.clip(using: .evenOdd)
        super.draw(at: point, in: context)
        context.restoreGState()
        MainActor.assumeIsolated { words.forEach { target.draw($0, in: canvas) } }
    }

    /// Characters drawn in another way than the text has them, with where and how: `!record` as another word, an
    /// overdue date in the color the theme has for it (the date turns overdue without an edit).
    private struct DrawnWord: @unchecked Sendable {
        let rect: CGRect
        let text: String
        let baseline: CGFloat
        let font: PlatformFont
        let color: PlatformColor
        var strikethrough = 0
        /// The marks of the search under the word, which are left out with the characters.
        var marks: [(rect: CGRect, color: PlatformColor)] = []
    }

    @MainActor
    private func recordWords(at point: CGPoint) -> [DrawnWord] {
        guard let chrome else { return [] }
        let base = elementStart
        var words: [DrawnWord] = []
        forEachRun(.editorRecordHeading) { fragment, run, value in
            guard let text = value as? String else { return }
            let all = fragment.attributedString.string as NSString
            let line = NSRange(location: base, length: all.length)
            if chrome.isLineRevealed(line, endsWithNewline: all.hasSuffix("\n")) { return }
            let attributes = fragment.attributedString.attributes(at: run.location, effectiveRange: nil)
            words.append(
                DrawnWord(
                    rect: Self.bounds(of: run, in: fragment, at: point), text: text,
                    baseline: point.y + fragment.typographicBounds.minY + fragment.glyphOrigin.y,
                    font: attributes[.font] as? PlatformFont ?? chrome.style.baseFont,
                    color: attributes[.foregroundColor] as? PlatformColor ?? chrome.style.color(.text)))
        }
        return words
    }

    /// The overdue dates of a theme with its own pair (`overdue.*`): the text of the date would not read on it.
    @MainActor
    private func overdueWords(at point: CGPoint) -> [DrawnWord] {
        guard let chrome, let pair = chrome.style.overdueChip else { return [] }
        let base = elementStart
        var words: [DrawnWord] = []
        forEachRun(.editorChip) { fragment, run, value in
            guard value as? String == ChipKind.date.rawValue,
                !chrome.isRevealed(NSRange(location: base + run.location, length: run.length))
            else { return }
            let text = (fragment.attributedString.string as NSString).substring(with: run)
            guard DateChip.urgency(ofText: text) == .overdue else { return }
            let attributes = fragment.attributedString.attributes(at: run.location, effectiveRange: nil)
            words.append(
                DrawnWord(
                    rect: Self.bounds(of: run, in: fragment, at: point), text: text,
                    baseline: point.y + fragment.typographicBounds.minY + fragment.glyphOrigin.y,
                    font: attributes[.font] as? PlatformFont ?? chrome.style.baseFont, color: pair.text,
                    strikethrough: attributes[.strikethroughStyle] as? Int ?? 0,
                    marks: searchMarks(in: run, of: fragment, at: point)))
        }
        return words
    }

    /// The backgrounds the search gives to its matches (`showSearchMatches`), where they reach into `run`.
    @MainActor
    private func searchMarks(
        in run: NSRange, of fragment: NSTextLineFragment, at point: CGPoint
    ) -> [(rect: CGRect, color: PlatformColor)] {
        guard let manager = textLayoutManager else { return [] }
        let document = manager.documentRange.location
        let base = elementStart
        guard let start = manager.location(document, offsetBy: base + run.location) else { return [] }
        var marks: [(rect: CGRect, color: PlatformColor)] = []
        manager.enumerateRenderingAttributes(from: start, reverse: false) { manager, attributes, range in
            let lower = manager.offset(from: document, to: range.location) - base
            guard lower < NSMaxRange(run) else { return false }
            let upper = manager.offset(from: document, to: range.endLocation) - base
            let from = max(lower, run.location)
            let length = min(upper, NSMaxRange(run)) - from
            if length > 0, let color = attributes[.backgroundColor] as? PlatformColor {
                let part = NSRange(location: from, length: length)
                marks.append((Self.bounds(of: part, in: fragment, at: point), color))
            }
            return true
        }
        return marks
    }

    @MainActor
    private func draw(_ word: DrawnWord, in context: CGContext) {
        for mark in word.marks {
            context.setFillColor(mark.color.cgColor)
            context.fill(mark.rect)
        }
        let origin = CGPoint(x: word.rect.minX, y: word.baseline - word.font.ascender)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: word.font, .foregroundColor: word.color, .strikethroughStyle: word.strikethrough,
        ]
        #if canImport(AppKit)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        (word.text as NSString).draw(at: origin, withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        (word.text as NSString).draw(at: origin, withAttributes: attributes)
        UIGraphicsPopContext()
        #endif
    }

    /// The grey name of the column after the end of a directive line of a table (docs/22). It is drawn, not text:
    /// the caret and the selection never reach it and the file does not have it.
    @MainActor
    private func drawTableHints(at point: CGPoint, in context: CGContext) {
        guard let chrome else { return }
        forEachRun(.editorTableHint) { fragment, run, value in
            guard let hint = value as? String else { return }
            let characters = fragment.attributedString.string as NSString
            let rest = characters.substring(from: NSMaxRange(run))
            guard rest.allSatisfy(\.isNewline) else { return }
            let font =
                fragment.attributedString.attribute(.font, at: run.location, effectiveRange: nil) as? PlatformFont
            let size = (font?.pointSize ?? 13) * 0.92
            let hintFont = PlatformFont.systemFont(ofSize: size)
            let typographic = fragment.typographicBounds
            let baseline = point.y + typographic.minY + fragment.glyphOrigin.y
            let attributes: [NSAttributedString.Key: Any] = [
                .font: hintFont, .foregroundColor: chrome.style.color(.textMuted).withAlphaComponent(0.75),
            ]
            let width = (hint as NSString).size(withAttributes: attributes).width
            let origin = CGPoint(
                x: point.x + Self.hintX(of: typographic, width: width, rightToLeft: Self.isRightToLeft(fragment)),
                y: baseline - hintFont.ascender)
            #if canImport(AppKit)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            (hint as NSString).draw(at: origin, withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
            #else
            UIGraphicsPushContext(context)
            (hint as NSString).draw(at: origin, withAttributes: attributes)
            UIGraphicsPopContext()
            #endif
        }
    }

    /// Where the hint starts in the coordinates of its line: 18 points after the end of the text, which is on the left
    /// of a line written right to left.
    static func hintX(of typographic: CGRect, width: CGFloat, rightToLeft: Bool) -> CGFloat {
        rightToLeft ? typographic.minX - 18 - width : typographic.minX + typographic.width + 18
    }

    /// Whether a line is laid out right to left (docs/03, "Text direction": the editor gives it that direction).
    static func isRightToLeft(_ fragment: NSTextLineFragment) -> Bool {
        let text = fragment.attributedString
        guard fragment.characterRange.location < text.length else { return false }
        let paragraph = text.attribute(.paragraphStyle, at: fragment.characterRange.location, effectiveRange: nil)
        return (paragraph as? NSParagraphStyle)?.baseWritingDirection == .rightToLeft
    }

    /// The hint reaches beyond the line, so the fragment says it draws there: `nil` without a hint, else whether
    /// the line is right to left (the hint is on its left).
    private var tableHintSide: Bool? {
        for fragment in textLineFragments {
            var found = false
            fragment.attributedString.enumerateAttribute(
                .editorTableHint, in: fragment.characterRange, options: [.longestEffectiveRangeNotRequired]
            ) { value, _, stop in
                if value != nil {
                    found = true
                    stop.pointee = true
                }
            }
            if found { return Self.isRightToLeft(fragment) }
        }
        return nil
    }

    @MainActor
    private func drawChips(at point: CGPoint, in context: CGContext) {
        guard let chrome else { return }
        let base = elementStart
        forEachRun(.editorChip) { fragment, run, value in
            guard let raw = value as? String, let kind = ChipKind(rawValue: raw) else { return }
            if chrome.isRevealed(NSRange(location: base + run.location, length: run.length)) { return }
            let rect = Self.pill(of: Self.bounds(of: run, in: fragment, at: point), run: run, in: fragment, at: point)
            let text = fragment.attributedString.attributedSubstring(from: run).string
            context.setFillColor(chipColor(kind, text: text, chrome: chrome))
            let look = chrome.style.tokens.style
            let radius = look.chips == .capsule ? rect.height / 2 : look.corners.radius(8, in: rect.size)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
    }

    @MainActor
    private func chipColor(_ kind: ChipKind, text: String, chrome: EditorChrome) -> CGColor {
        switch kind {
        case .tag: return chrome.style.color(.tagBG).cgColor
        case .badge: return chrome.style.color(.badgeBG).cgColor
        case .date:
            switch DateChip.urgency(ofText: text) {
            case .overdue:
                if let pair = chrome.style.overdueChip { return pair.background.cgColor }
                return chrome.style.stateColor(.stateDanger).withAlphaComponent(0.22).cgColor
            case .today: return chrome.style.stateColor(.stateWarning).withAlphaComponent(0.30).cgColor
            case .later, nil: break
            }
            return chrome.style.color(.dateBG).cgColor
        }
    }

    /// The pill of a chip: the width of the token with a little padding, and a band around the letters (cap height
    /// plus a margin above and below the baseline), so that the pills of consecutive lines leave a gap.
    static func pill(of rect: CGRect, run: NSRange, in fragment: NSTextLineFragment, at point: CGPoint) -> CGRect {
        let font = fragment.attributedString.attribute(.font, at: run.location, effectiveRange: nil) as? PlatformFont
        let capHeight = font?.capHeight ?? rect.height * 0.6
        let baseline = point.y + fragment.typographicBounds.minY + fragment.glyphOrigin.y
        let top = baseline - capHeight - 2.5
        let bottom = baseline + 3.5
        let band = CGRect(x: rect.minX, y: top, width: rect.width, height: bottom - top)
        return band.insetBy(dx: -2, dy: 0).intersection(rect.insetBy(dx: -4, dy: 0))
    }

    /// The box of the characters of `run`. In a line written right to left the text runs from the right: the end of
    /// a run is on the left of its start, and the end of the line at its left edge.
    static func bounds(of run: NSRange, in fragment: NSTextLineFragment, at point: CGPoint) -> CGRect {
        let typographic = fragment.typographicBounds
        let rightToLeft = isRightToLeft(fragment)
        let startX = fragment.locationForCharacter(at: run.location).x
        let reachesEnd = run.location + run.length >= fragment.characterRange.location + fragment.characterRange.length
        let lineEnd = rightToLeft ? 0 : typographic.width
        let endX = reachesEnd ? lineEnd : fragment.locationForCharacter(at: run.location + run.length).x
        return CGRect(
            x: point.x + typographic.minX + min(startX, endX), y: point.y + typographic.minY,
            width: abs(endX - startX), height: typographic.height)
    }

    @MainActor
    private func forEachRun(
        _ key: NSAttributedString.Key, _ body: (NSTextLineFragment, NSRange, Any) -> Void
    ) {
        for fragment in textLineFragments {
            let text = fragment.attributedString
            text.enumerateAttribute(key, in: fragment.characterRange, options: []) { value, range, _ in
                if let value { body(fragment, range, value) }
            }
        }
    }
}

/// The delegate that hands out `ChipLayoutFragment`s; shared by `NSTextView` and `UITextView`.
final class FragmentFactory: NSObject, NSTextLayoutManagerDelegate {
    let chrome: EditorChrome

    init(chrome: EditorChrome) {
        self.chrome = chrome
    }

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = ChipLayoutFragment(textElement: textElement, range: textElement.elementRange)
        fragment.chrome = chrome
        return fragment
    }
}
#endif
