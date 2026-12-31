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
    /// `!record` in the heading of a habit: the value is the word drawn instead of it (docs/07).
    static let editorRecordHeading = NSAttributedString.Key("note62.recordHeading")
    /// Value: the grey text drawn after the end of a directive line of a table (docs/22). Not part of the text.
    static let editorTableHint = NSAttributedString.Key("note62.tableHint")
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
    /// Replaces the background of the theme under the text.
    private let background: RGBA?
    private let fontName: String
    private var attributeCache: [TextStyle: [NSAttributedString.Key: Any]] = [:]
    private var fontCache: [FontKey: PlatformFont] = [:]
    private var paragraphCache: [Int: NSParagraphStyle] = [:]
    private var directedCache: [DirectedKey: NSParagraphStyle] = [:]

    private struct DirectedKey: Hashable {
        var columns: Int
        var direction: TextDirection
    }

    private struct FontKey: Hashable {
        var size: Double
        var bold: Bool
        var italic: Bool
    }

    /// The default size of the editor font: `TextSize.default` (13 pt) on the Mac, 16 pt on iOS (docs/03).
    static var defaultFontSize: CGFloat {
        #if canImport(AppKit)
        CGFloat(TextSize.default)
        #else
        16
        #endif
    }

    /// - Parameters:
    ///   - appearance: falls back to the first appearance the theme defines when it has not this one.
    ///   - accent: the accent color of the user, replaces the `accent` token.
    init(
        theme: Theme, appearance: Appearance, fontSize: CGFloat = EditorStyle.defaultFontSize, accent: RGBA? = nil,
        lineHeight: CGFloat? = nil, background: RGBA? = nil
    ) {
        self.background = background
        let usable = theme.supports(appearance) ? appearance : (theme.appearances.first ?? .light)
        self.lineHeight = lineHeight
        self.theme = theme
        self.appearance = usable
        self.fontSize = fontSize
        // A theme always resolves the appearances it declares.
        // The accent of the user is global: keep it readable on this page (the same rule as the preview).
        guard
            let resolved = theme.resolved(usable, accent: theme.readableAccent(accent, in: usable))
                ?? Theme.note62.resolved(.light, accent: Theme.note62.readableAccent(accent, in: .light))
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

    /// The color of the marks of a state: the one of the system, or `state.*` of a theme that sets it.
    func stateColor(_ token: ColorToken) -> PlatformColor {
        if tokens.sets(token) { return tokens[token].platformColor }
        return switch token {
        case .stateDanger, .stateDangerText: .systemRed
        case .stateSuccess: .systemGreen
        default: .systemOrange
        }
    }

    /// The pair of an overdue date, of a theme that sets it (`overdue.*`). `nil`: the red over the color of a date.
    var overdueChip: (background: PlatformColor, text: PlatformColor)? {
        guard tokens.sets(.overdueBG) || tokens.sets(.overdueFG) else { return nil }
        return (tokens[.overdueBG].platformColor, tokens[.overdueFG].platformColor)
    }

    var backgroundColor: PlatformColor { (background ?? tokens[.background]).platformColor }
    var cursorColor: PlatformColor { tokens[.cursor].platformColor }
    var selectionColor: PlatformColor { tokens[.selection].platformColor }

    /// The attributes of text that no token covers.
    var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: baseFont, .foregroundColor: color(.text), .paragraphStyle: lineStyle,
        ]
    }

    /// The paragraph style of a line without a hanging indent.
    var lineStyle: NSParagraphStyle {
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

    /// The paragraph style of a line with a direction of its own (docs/03, "Text direction"): its base writing
    /// direction and the alignment to its side. The hanging indent is measured from the start of the line, so it
    /// mirrors with it.
    func paragraphStyle(columns: Int, direction: TextDirection) -> NSParagraphStyle {
        let key = DirectedKey(columns: columns, direction: direction)
        if let cached = directedCache[key] { return cached }
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(hangingStyle(columns: columns))
        style.baseWritingDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        style.alignment = direction == .rightToLeft ? .right : .left
        directedCache[key] = style
        return style
    }

    func font(size: CGFloat, bold: Bool, italic: Bool) -> PlatformFont {
        let key = FontKey(size: Double(size), bold: bold, italic: italic)
        if let cached = fontCache[key] { return cached }
        let made = EditorStyle.makeFont(name: fontName, size: size, bold: bold, italic: italic)
        fontCache[key] = made
        return made
    }

    /// The font of a family or a full or PostScript name, `nil` when the system has no such font.
    private static func installedFont(named name: String, size: CGFloat) -> PlatformFont? {
        if let exact = PlatformFont(name: name, size: size) { return exact }
        #if canImport(AppKit)
        guard NSFontManager.shared.availableFontFamilies.contains(name) else { return nil }
        return PlatformFont(descriptor: NSFontDescriptor(fontAttributes: [.family: name]), size: size)
        #else
        guard UIFont.familyNames.contains(name) else { return nil }
        return PlatformFont(descriptor: UIFontDescriptor(fontAttributes: [.family: name]), size: size)
        #endif
    }

    /// `system-mono` and `system` are the system fonts, anything else a family name (the system monospaced font
    /// when the family is not installed).
    static func makeFont(name: String, size: CGFloat, bold: Bool, italic: Bool) -> PlatformFont {
        var font: PlatformFont
        switch name {
        case "system": font = PlatformFont.systemFont(ofSize: size)
        case "system-mono": font = PlatformFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case "system-serif":
            let base = PlatformFont.systemFont(ofSize: size)
            font = base.fontDescriptor.withDesign(.serif).flatMap { PlatformFont(descriptor: $0, size: size) } ?? base
        default:
            // A family that is not installed gives the system monospaced font, never a proportional one.
            font =
                installedFont(named: name, size: size)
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
