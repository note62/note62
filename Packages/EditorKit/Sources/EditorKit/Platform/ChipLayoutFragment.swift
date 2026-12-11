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

/// Draws chips (`@date`, `#tag`, badges) behind the text and the circles of tasks over it. The text of the
/// document is never replaced; a chip is only another way to draw the same characters.
final class ChipLayoutFragment: NSTextLayoutFragment {
    // The chrome is read on the main thread during drawing, as everything else of the text view.
    nonisolated(unsafe) weak var chrome: EditorChrome?

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.insetBy(dx: -6, dy: -3)
    }

    private var elementStart: Int {
        guard let manager = textLayoutManager, let start = textElement?.elementRange?.location else { return 0 }
        return manager.offset(from: manager.documentRange.location, to: start)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        // Drawing happens on the main thread; the style and the selection live there.
        nonisolated(unsafe) let target = self
        nonisolated(unsafe) let canvas = context
        MainActor.assumeIsolated { target.drawChips(at: point, in: canvas) }
        super.draw(at: point, in: context)
        MainActor.assumeIsolated { target.drawTasks(at: point, in: canvas) }
    }

    @MainActor
    private func drawChips(at point: CGPoint, in context: CGContext) {
        guard let chrome else { return }
        let base = elementStart
        forEachRun(.editorChip) { fragment, run, value in
            guard let raw = value as? String, let kind = ChipKind(rawValue: raw) else { return }
            if chrome.isRevealed(NSRange(location: base + run.location, length: run.length)) { return }
            let rect = bounds(of: run, in: fragment, at: point).insetBy(dx: -2, dy: 1)
            let text = fragment.attributedString.attributedSubstring(from: run).string
            context.setFillColor(chipColor(kind, text: text, chrome: chrome))
            let radius = min(rect.height / 2, 8)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
    }

    @MainActor
    private func drawTasks(at point: CGPoint, in context: CGContext) {
        guard let chrome else { return }
        forEachRun(.editorTask) { fragment, run, value in
            guard let raw = (value as? NSNumber)?.intValue, let state = TaskDrawing(rawValue: raw) else { return }
            let rect = bounds(of: run, in: fragment, at: point)
            let side = min(rect.height * 0.62, rect.width * 0.9)
            let circle = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            drawTask(state, in: circle, context: context, chrome: chrome)
        }
    }

    @MainActor
    private func chipColor(_ kind: ChipKind, text: String, chrome: EditorChrome) -> CGColor {
        switch kind {
        case .tag: return chrome.style.color(.tagBG).cgColor
        case .badge: return chrome.style.color(.badgeBG).cgColor
        case .date:
            if let due = DateChip.parse(text) {
                switch DateChip.urgency(of: due) {
                case .overdue: return PlatformColor.systemRed.withAlphaComponent(0.22).cgColor
                case .today: return PlatformColor.systemOrange.withAlphaComponent(0.30).cgColor
                case .later: break
                }
            }
            return chrome.style.color(.dateBG).cgColor
        }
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

    @MainActor
    private func drawTask(_ state: TaskDrawing, in circle: CGRect, context: CGContext, chrome: EditorChrome) {
        let accent = chrome.style.color(.accent).cgColor
        let muted = chrome.style.color(.textMuted).cgColor
        context.saveGState()
        context.setLineWidth(1.5)
        switch state {
        case .done:
            context.setFillColor(muted)
            context.fillEllipse(in: circle)
            context.setStrokeColor(chrome.style.backgroundColor.cgColor)
            context.setLineWidth(1.6)
            context.move(to: CGPoint(x: circle.minX + circle.width * 0.28, y: circle.midY))
            context.addLine(to: CGPoint(x: circle.minX + circle.width * 0.44, y: circle.minY + circle.height * 0.68))
            context.addLine(to: CGPoint(x: circle.minX + circle.width * 0.74, y: circle.minY + circle.height * 0.32))
            context.strokePath()
        case .inProgress:
            context.setStrokeColor(accent)
            context.strokeEllipse(in: circle.insetBy(dx: 0.75, dy: 0.75))
            context.setFillColor(accent)
            context.move(to: CGPoint(x: circle.midX, y: circle.midY))
            context.addArc(
                center: CGPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2 - 2.2, startAngle: .pi / 2,
                endAngle: -.pi / 2, clockwise: false)
            context.closePath()
            context.fillPath()
        case .cancelled:
            context.setStrokeColor(muted)
            context.strokeEllipse(in: circle.insetBy(dx: 0.75, dy: 0.75))
            context.move(to: CGPoint(x: circle.minX + 2, y: circle.midY))
            context.addLine(to: CGPoint(x: circle.maxX - 2, y: circle.midY))
            context.strokePath()
        case .open:
            context.setStrokeColor(accent)
            context.strokeEllipse(in: circle.insetBy(dx: 0.75, dy: 0.75))
        }
        context.restoreGState()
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
