#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit
import ThemeKit

#if canImport(AppKit)
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#else
import UIKit

typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#endif

extension NSAttributedString.Key {
    /// Value: the raw value of a `ChipKind`. The text stays in the file; only the drawing differs.
    static let editorChip = NSAttributedString.Key("note62.chip")
    /// Value: an `NSNumber` with the `rawValue` of `TaskDrawing`: 0 open, 1 in progress, 2 done, 3 cancelled.
    static let editorTask = NSAttributedString.Key("note62.task")
}

/// The look of the editor: fonts and the colors of one appearance of a theme, and the attributes of the
/// text styles. Immutable; the editor gets a new one when the theme, the size or the appearance changes.
@MainActor
final class EditorStyle {
    let theme: Theme
    let appearance: Appearance
    let fontSize: CGFloat
    /// The minimum height of a line; `nil` leaves it to the font.
    let lineHeight: CGFloat?
    let tokens: ResolvedTokens
    private let fontName: String
    private var attributeCache: [TextStyle: [NSAttributedString.Key: Any]] = [:]
    private var fontCache: [FontKey: PlatformFont] = [:]
    private var paragraphCache: [Int: NSParagraphStyle] = [:]

    private struct FontKey: Hashable {
        var size: Double
        var bold: Bool
        var italic: Bool
    }

    /// The default size of the editor font: 14 pt on the Mac, 16 pt on iOS (docs/03).
    static var defaultFontSize: CGFloat {
        #if canImport(AppKit)
        14
        #else
        16
        #endif
    }

    /// - Parameters:
    ///   - appearance: falls back to the first appearance the theme defines when it has not this one.
    ///   - accent: the accent color of the user, replaces the `accent` token.
    init(
        theme: Theme, appearance: Appearance, fontSize: CGFloat = EditorStyle.defaultFontSize, accent: RGBA? = nil,
        lineHeight: CGFloat? = nil
    ) {
        let usable = theme.supports(appearance) ? appearance : (theme.appearances.first ?? .light)
        self.lineHeight = lineHeight
        self.theme = theme
        self.appearance = usable
        self.fontSize = fontSize
        // A theme always resolves the appearances it declares.
        guard let resolved = theme.resolved(usable, accent: accent) ?? Theme.note62.resolved(.light, accent: accent)
        else {
            preconditionFailure("The built-in theme has no light appearance")
        }
        tokens = resolved
        fontName = theme.fonts.editor
        baseFont = EditorStyle.makeFont(name: theme.fonts.editor, size: fontSize, bold: false, italic: false)
        characterWidth = ("0" as NSString).size(withAttributes: [.font: baseFont]).width
    }

    /// The font of normal text.
    let baseFont: PlatformFont
    /// The width of a character, the editor font is monospaced.
    let characterWidth: CGFloat

    func color(_ role: ColorRole) -> PlatformColor {
        guard let token = ColorToken(rawValue: role.rawValue) else { return PlatformColor.labelFallback }
        return tokens[token].platformColor
    }

    var backgroundColor: PlatformColor { tokens[.background].platformColor }
    var cursorColor: PlatformColor { tokens[.cursor].platformColor }
    var selectionColor: PlatformColor { tokens[.selection].platformColor }

    /// The attributes of text that no token covers.
    var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: baseFont, .foregroundColor: color(.text), .paragraphStyle: lineStyle,
        ]
    }

    /// The paragraph style of a line without a hanging indent.
    private var lineStyle: NSParagraphStyle {
        guard let lineHeight else { return NSParagraphStyle.default }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        return style
    }

    func attributes(for style: TextStyle) -> [NSAttributedString.Key: Any] {
        if let cached = attributeCache[style] { return cached }
        var result: [NSAttributedString.Key: Any] = [:]
        let size = fontSize * (style.sizeScale ?? 1)
        let bold = style.bold || (style.followsHighlightBold && tokens.highlightBold)
        if bold || style.italic || size != fontSize {
            result[.font] = font(size: size, bold: bold, italic: style.italic)
        }
        if let foreground = style.foreground { result[.foregroundColor] = color(foreground) }
        if let background = style.background { result[.backgroundColor] = color(background) }
        if style.strikethrough { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let chip = style.chip { result[.editorChip] = chip.rawValue }
        if let task = style.taskState {
            // The text of the checkbox is invisible; the circle is drawn over it.
            result[.foregroundColor] = PlatformColor.clear
            result[.editorTask] = NSNumber(value: TaskDrawing(task).rawValue)
        }
        attributeCache[style] = result
        return result
    }

    /// A paragraph style whose continuation lines start `columns` characters from the left.
    func hangingStyle(columns: Int) -> NSParagraphStyle {
        if let cached = paragraphCache[columns] { return cached }
        let style = NSMutableParagraphStyle()
        if let lineHeight { style.minimumLineHeight = lineHeight }
        style.headIndent = CGFloat(columns) * characterWidth
        paragraphCache[columns] = style
        return style
    }

    func font(size: CGFloat, bold: Bool, italic: Bool) -> PlatformFont {
        let key = FontKey(size: Double(size), bold: bold, italic: italic)
        if let cached = fontCache[key] { return cached }
        let made = EditorStyle.makeFont(name: fontName, size: size, bold: bold, italic: italic)
        fontCache[key] = made
        return made
    }

    /// A family whose faces are named like the files of the font projects (`JetBrainsMono-SemiBoldItalic`): bold
    /// text uses the SemiBold face, as in the design (docs/09). `nil` when the family has no such faces installed.
    private static func styledFont(family: String, size: CGFloat, bold: Bool, italic: Bool) -> PlatformFont? {
        guard !["system", "system-mono", "system-serif"].contains(family) else { return nil }
        let base = family.replacingOccurrences(of: " ", with: "")
        let weight = bold ? "SemiBold" : "Regular"
        let face: String
        switch (bold, italic) {
        case (false, false): face = "Regular"
        case (false, true): face = "Italic"
        case (true, false): face = weight
        case (true, true): face = weight + "Italic"
        }
        return PlatformFont(name: "\(base)-\(face)", size: size)
    }

    /// `system-mono` and `system` are the system fonts, anything else a family name (the system monospaced font
    /// when the family is not installed).
    static func makeFont(name: String, size: CGFloat, bold: Bool, italic: Bool) -> PlatformFont {
        if let styled = styledFont(family: name, size: size, bold: bold, italic: italic) { return styled }
        var font: PlatformFont
        switch name {
        case "system": font = PlatformFont.systemFont(ofSize: size)
        case "system-mono": font = PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
        default:
            font =
                PlatformFont(name: name, size: size)
                ?? PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        guard bold || italic else { return font }
        #if canImport(AppKit)
        var traits = NSFontDescriptor.SymbolicTraits()
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        font = PlatformFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size) ?? font
        #else
        var traits = UIFontDescriptor.SymbolicTraits()
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            font = PlatformFont(descriptor: descriptor, size: size)
        }
        #endif
        return font
    }
}

/// The state of a task as the editor draws it.
enum TaskDrawing: Int {
    case open = 0
    case inProgress = 1
    case done = 2
    case cancelled = 3

    init(_ state: TaskMarkerState) {
        switch state {
        case .open: self = .open
        case .inProgress: self = .inProgress
        case .done: self = .done
        case .cancelled: self = .cancelled
        }
    }
}

extension PlatformColor {
    static var labelFallback: PlatformColor {
        #if canImport(AppKit)
        .labelColor
        #else
        .label
        #endif
    }
}

extension RGBA {
    var platformColor: PlatformColor {
        #if canImport(AppKit)
        nsColor
        #else
        uiColor
        #endif
    }
}
#endif
