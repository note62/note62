import Foundation
import CoreGraphics
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Draws chips (`@date`, `#tag`) and task circles *behind/over* the unchanged characters.
/// The text in the document is never replaced; the chip is only a different way of drawing the same range.
final class ChipLayoutFragment: NSTextLayoutFragment {
    weak var chrome: EditorChrome?

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.insetBy(dx: -6, dy: -3)
    }

    private var elementStart: Int {
        guard let m = textLayoutManager, let start = textElement?.elementRange?.location else { return 0 }
        return m.offset(from: m.documentRange.location, to: start)
    }

    override func draw(at point: CGPoint, in ctx: CGContext) {
        let base = elementStart
        // 1) chip backgrounds under the text
        forEachRun(.n62Chip) { lf, run, value in
            guard let kind = value as? String else { return }
            let abs = NSRange(location: base + run.location, length: run.length)
            if chrome?.isRevealed(abs) == true { return }
            let r = rect(lf, run, point).insetBy(dx: -2, dy: 1)
            var color = Theme.rgb(0x6639BA, alpha: 0.14)
            if kind == "date" {
                color = Theme.rgb(0x1F6FEB, alpha: 0.16)
                let text = lf.attributedString.attributedSubstring(from: run).string
                if let p = DateText.parse(text) {
                    let cal = Calendar.current
                    if cal.isDateInToday(p.date) { color = Theme.rgb(0xF0883E, alpha: 0.28) }
                    else if p.date < Date() { color = Theme.rgb(0xCF222E, alpha: 0.20) }
                }
            }
            ctx.setFillColor(color.cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(r.height / 2, 8), cornerHeight: min(r.height / 2, 8), transform: nil))
            ctx.fillPath()
        }
        super.draw(at: point, in: ctx)
        // 2) task circles over the (transparent) `[ ]`
        forEachRun(.n62Task) { lf, run, value in
            guard let st = (value as? NSNumber)?.intValue else { return }
            let r = rect(lf, run, point)
            let d = min(r.height * 0.62, r.width * 0.9)
            let c = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
            drawTask(st, in: c, ctx)
        }
    }

    private func rect(_ lf: NSTextLineFragment, _ run: NSRange, _ point: CGPoint) -> CGRect {
        let b = lf.typographicBounds
        let x0 = lf.locationForCharacter(at: run.location).x
        let x1 = run.location + run.length >= lf.characterRange.location + lf.characterRange.length
            ? b.width : lf.locationForCharacter(at: run.location + run.length).x
        return CGRect(x: point.x + b.minX + x0, y: point.y + b.minY, width: max(0, x1 - x0), height: b.height)
    }

    private func forEachRun(_ key: NSAttributedString.Key, _ body: (NSTextLineFragment, NSRange, Any) -> Void) {
        for lf in textLineFragments {
            lf.attributedString.enumerateAttribute(key, in: lf.characterRange, options: []) { value, range, _ in
                if let value { body(lf, range, value) }
            }
        }
    }

    private func drawTask(_ state: Int, in c: CGRect, _ ctx: CGContext) {
        let blue = Theme.rgb(0x1F6FEB).cgColor
        let gray = Theme.rgb(0x8C959F).cgColor
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        switch state {
        case 2:
            ctx.setFillColor(gray); ctx.fillEllipse(in: c)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(1.6)
            ctx.move(to: CGPoint(x: c.minX + c.width * 0.28, y: c.midY))
            ctx.addLine(to: CGPoint(x: c.minX + c.width * 0.44, y: c.minY + c.height * 0.68))
            ctx.addLine(to: CGPoint(x: c.minX + c.width * 0.74, y: c.minY + c.height * 0.32))
            ctx.strokePath()
        case 1:
            ctx.setStrokeColor(blue); ctx.strokeEllipse(in: c.insetBy(dx: 0.75, dy: 0.75))
            ctx.setFillColor(blue)
            ctx.move(to: CGPoint(x: c.midX, y: c.midY))
            ctx.addArc(center: CGPoint(x: c.midX, y: c.midY), radius: c.width / 2 - 2.2, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: false)
            ctx.closePath(); ctx.fillPath()
        case 3:
            ctx.setStrokeColor(gray); ctx.strokeEllipse(in: c.insetBy(dx: 0.75, dy: 0.75))
            ctx.move(to: CGPoint(x: c.minX + 2, y: c.midY)); ctx.addLine(to: CGPoint(x: c.maxX - 2, y: c.midY)); ctx.strokePath()
        default:
            ctx.setStrokeColor(blue); ctx.strokeEllipse(in: c.insetBy(dx: 0.75, dy: 0.75))
        }
        ctx.restoreGState()
    }
}

/// Delegate that hands out `ChipLayoutFragment`s. Shared by NSTextView and UITextView.
final class FragmentFactory: NSObject, NSTextLayoutManagerDelegate {
    let chrome: EditorChrome
    init(chrome: EditorChrome) { self.chrome = chrome }
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation, in textElement: NSTextElement) -> NSTextLayoutFragment {
        let f = ChipLayoutFragment(textElement: textElement, range: textElement.elementRange)
        f.chrome = chrome
        return f
    }
}
