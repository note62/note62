import Foundation
import CoreGraphics
#if canImport(AppKit)
import AppKit
typealias PFont = NSFont
typealias PColor = NSColor
#else
import UIKit
typealias PFont = UIFont
typealias PColor = UIColor
#endif

extension NSAttributedString.Key {
    /// Value: "date" or "tag". The text stays in the file; only the drawing differs.
    static let n62Chip = NSAttributedString.Key("n62.chip")
    /// Value: NSNumber 0 open, 1 in progress, 2 done, 3 cancelled.
    static let n62Task = NSAttributedString.Key("n62.task")
}

enum Theme {
    #if canImport(AppKit)
    static let baseSize: CGFloat = 14
    static func dyn(_ light: UInt32, _ dark: UInt32) -> PColor {
        PColor(name: nil) { ap in
            let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        }
    }
    #else
    static let baseSize: CGFloat = 16
    static func dyn(_ light: UInt32, _ dark: UInt32) -> PColor {
        PColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) }
    }
    #endif
    static func rgb(_ v: UInt32, alpha: CGFloat = 1) -> PColor {
        PColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
    }

    static let text = dyn(0x1F2328, 0xE6EDF3)
    static let gray = dyn(0x8C959F, 0x7D8590)
    static let accent = dyn(0x1F6FEB, 0x58A6FF)
    static let orange = dyn(0xBC4C00, 0xF0883E)
    static let red = dyn(0xCF222E, 0xFF7B72)
    static let codeBg = dyn(0xEFF1F3, 0x2A2F36)
    static let fmBg = dyn(0xF3F4F6, 0x22272E)
    static let hlBg = dyn(0xFFF2A8, 0x5C4B00)

    static func font(size: CGFloat = baseSize, bold: Bool = false, italic: Bool = false) -> PFont {
        let f = PFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        guard italic else { return f }
        #if canImport(AppKit)
        let d = f.fontDescriptor.withSymbolicTraits(.italic)
        return PFont(descriptor: d, size: size) ?? f
        #else
        if let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) { return PFont(descriptor: d, size: size) }
        return f
        #endif
    }

    static let charWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: font()]).width

    static func style(hanging columns: Int) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.headIndent = CGFloat(columns) * charWidth
        return p
    }

    static let base: [NSAttributedString.Key: Any] = [
        .font: font(), .foregroundColor: text, .paragraphStyle: NSParagraphStyle.default,
    ]

    private static var styleCache: [Int: NSParagraphStyle] = [:]

    static func attributes(for kind: Kind, arg: Int) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .heading:
            let scale: CGFloat = arg == 1 ? 1.4 : arg == 2 ? 1.25 : arg == 3 ? 1.1 : 1.0
            return [.font: font(size: baseSize * scale, bold: true)]
        case .headingMark, .mark: return [.foregroundColor: gray]
        case .bold: return [.font: font(bold: true)]
        case .italic: return [.font: font(italic: true)]
        case .strike: return [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: gray]
        case .highlight: return [.backgroundColor: hlBg]
        case .code: return [.backgroundColor: codeBg]
        case .codeBlock: return [.backgroundColor: codeBg, .foregroundColor: dyn(0x0A3069, 0xA5D6FF)]
        case .fenceMark: return [.backgroundColor: codeBg, .foregroundColor: gray]
        case .frontmatter: return [.backgroundColor: fmBg, .foregroundColor: gray]
        case .fmKey: return [.foregroundColor: accent]
        case .link: return [.foregroundColor: accent]
        case .tag: return [.foregroundColor: dyn(0x6639BA, 0xD2A8FF), .n62Chip: "tag"]
        case .date: return [.foregroundColor: dyn(0x0A3069, 0xA5D6FF), .n62Chip: "date"]
        case .priority: return [.foregroundColor: arg >= 3 ? red : orange, .font: font(bold: true)]
        case .taskBox: return [.foregroundColor: PColor.clear, .n62Task: NSNumber(value: arg)]
        case .taskDoneText: return [.foregroundColor: gray]
        case .taskCancelText: return [.foregroundColor: gray, .strikethroughStyle: NSUnderlineStyle.single.rawValue]
        case .listMarker: return [.foregroundColor: accent]
        case .quote: return [.foregroundColor: gray]
        case .callout: return [.foregroundColor: orange, .font: font(bold: true)]
        case .comment: return [.foregroundColor: gray, .font: font(italic: true)]
        case .hanging:
            if let s = styleCache[arg] { return [.paragraphStyle: s] }
            let s = style(hanging: arg)
            styleCache[arg] = s
            return [.paragraphStyle: s]
        }
    }
}
