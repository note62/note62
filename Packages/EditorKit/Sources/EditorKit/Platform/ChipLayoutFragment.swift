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
        if hasTableHint { bounds.size.width += 400 }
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
        MainActor.assumeIsolated {
            target.drawChips(at: point, in: canvas)
            target.drawTableHints(at: point, in: canvas)
        }
        super.draw(at: point, in: context)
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
            let origin = CGPoint(
                x: point.x + typographic.minX + typographic.width + 18, y: baseline - hintFont.ascender)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: hintFont, .foregroundColor: chrome.style.color(.textMuted).withAlphaComponent(0.75),
            ]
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

    /// The hint reaches beyond the line, so the fragment says it draws there.
    private var hasTableHint: Bool {
        textLineFragments.contains { fragment in
            var found = false
            fragment.attributedString.enumerateAttribute(
                .editorTableHint, in: fragment.characterRange, options: [.longestEffectiveRangeNotRequired]
            ) { value, _, stop in
                if value != nil {
                    found = true
                    stop.pointee = true
                }
            }
            return found
        }
    }

    @MainActor
    private func drawChips(at point: CGPoint, in context: CGContext) {
        guard let chrome else { return }
        let base = elementStart
        forEachRun(.editorChip) { fragment, run, value in
            guard let raw = value as? String, let kind = ChipKind(rawValue: raw) else { return }
            if chrome.isRevealed(NSRange(location: base + run.location, length: run.length)) { return }
            let rect = Self.pill(of: bounds(of: run, in: fragment, at: point), run: run, in: fragment, at: point)
            let text = fragment.attributedString.attributedSubstring(from: run).string
            context.setFillColor(chipColor(kind, text: text, chrome: chrome))
            let radius = min(rect.height / 2, 8)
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
            case .overdue: return PlatformColor.systemRed.withAlphaComponent(0.22).cgColor
            case .today: return PlatformColor.systemOrange.withAlphaComponent(0.30).cgColor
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

    private func bounds(of run: NSRange, in fragment: NSTextLineFragment, at point: CGPoint) -> CGRect {
        let typographic = fragment.typographicBounds
        let startX = fragment.locationForCharacter(at: run.location).x
        let reachesEnd = run.location + run.length >= fragment.characterRange.location + fragment.characterRange.length
        let endX = reachesEnd ? typographic.width : fragment.locationForCharacter(at: run.location + run.length).x
        return CGRect(
            x: point.x + typographic.minX + startX, y: point.y + typographic.minY, width: max(0, endX - startX),
            height: typographic.height)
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
