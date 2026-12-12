import SwiftUI
import ThemeKit

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The colors of the window around the editor (bars, lists, sidebar, chips), taken from the tokens of the active
/// theme (docs/14), so that the app follows the theme, the accent and the dark appearance. The values of the
/// default theme are the ones of the design (docs/09, `docs/design/hlavni-okno.html`). Shared by the Mac and the
/// iOS app.
public struct ThemePalette: Equatable, Sendable {
    /// The editor and the active tab.
    public var background: Color
    /// Bars and the sidebar.
    public var chrome: Color
    public var border: Color
    public var text: Color
    public var muted: Color
    /// Markers and chevrons.
    public var faint: Color
    public var accent: Color
    /// Background of the selected row and of chips.
    public var accentSoft: Color
    /// Text on ``accentSoft``.
    public var accentText: Color
    /// The font of the window (`fonts.ui` of the theme): `system` or the name of an installed family.
    public var uiFont: String
    /// The priority of a task (`!!`) and a tag (`#tag`) in a list of tasks.
    public var priority: Color
    public var tag: Color
    /// Overdue tasks.
    public var danger: Color
    public var dangerText: Color
    /// The diff of a proposal of the agent (docs/09): added and removed lines.
    public var addedBackground: Color
    public var addedText: Color
    public var removedBackground: Color
    public var removedText: Color

    public init(_ active: ActiveTheme) {
        let tokens =
            active.theme.resolved(active.appearance, accent: active.accent)
            ?? Theme.note62.resolved(.light, accent: active.accent) ?? Self.fallbackTokens
        background = tokens[.background].color
        // Option `tintedChrome` (with `chromeAmount`): the accent mixed into the bars and the sidebar.
        chrome = Self.chromeColor(tokens, options: active.options).color
        border = tokens[.border].color
        text = tokens[.text].color
        muted = tokens[.textMuted].color
        faint = tokens[.syntaxMarker].color
        accent = tokens[.accent].color
        accentSoft = tokens[.dateBG].color
        accentText = tokens[.dateFG].color
        uiFont = active.theme.fonts.ui
        priority = tokens[.syntaxPriority].color
        tag = tokens[.tagFG].color
        let dark = active.appearance == .dark
        danger = dark ? Color(red8: 0xF0, 0x6A, 0x5C) : Color(red8: 0xD9, 0x4A, 0x38)
        dangerText = dark ? Color(red8: 0xFF, 0x8A, 0x7A) : Color(red8: 0xB2, 0x38, 0x2A)
        addedBackground = dark ? Color(red8: 0x1B, 0x3A, 0x28) : Color(red8: 0xE9, 0xF7, 0xEE)
        addedText = dark ? Color(red8: 0x7D, 0xD9, 0x9E) : Color(red8: 0x1E, 0x6B, 0x3A)
        removedBackground = dark ? Color(red8: 0x45, 0x23, 0x23) : Color(red8: 0xFD, 0xEC, 0xEC)
        removedText = dark ? Color(red8: 0xFF, 0xA1, 0xA1) : Color(red8: 0x9B, 0x1C, 0x1C)
    }

    /// The color of the bars and the sidebar: the token, with the accent mixed in when the option is on.
    private static func chromeColor(_ tokens: ResolvedTokens, options: [String: OptionValue]) -> RGBA {
        guard case .bool(true)? = options["tintedChrome"], case .number(let amount)? = options["chromeAmount"] else {
            return tokens[.chrome]
        }
        return tokens[.accent].withAlpha(min(max(amount, 0), 1)).composited(over: tokens[.chrome])
    }

    public static let fallback = ThemePalette(
        ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))

    private static var fallbackTokens: ResolvedTokens {
        Theme.note62.resolved(.light) ?? { preconditionFailure("The built-in theme has no light appearance") }()
    }

    /// The font of the window at `size`: the one the theme names when the system has it, otherwise the system font.
    public func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        switch uiFont {
        case "system-mono": return .system(size: size, weight: weight, design: .monospaced)
        case "system-serif": return .system(size: size, weight: weight, design: .serif)
        case "system": return .system(size: size, weight: weight)
        default:
            return Self.isInstalled(uiFont, size: size)
                ? .custom(uiFont, size: size).weight(weight) : .system(size: size, weight: weight)
        }
    }

    private static func isInstalled(_ family: String, size: CGFloat) -> Bool {
        #if canImport(AppKit)
        NSFont(name: family, size: size) != nil || NSFontManager.shared.availableFontFamilies.contains(family)
        #else
        UIFont(name: family, size: size) != nil || !UIFont.fontNames(forFamilyName: family).isEmpty
        #endif
    }

    /// A hairline between the parts of the window.
    public var hairline: Color { border }
    /// Hover background of buttons and rows.
    public var hover: Color { text.opacity(0.06) }
    /// Field and segmented control backgrounds.
    public var control: Color { text.opacity(0.08) }
}

extension Color {
    fileprivate init(red8 red: Int, _ green: Int, _ blue: Int) {
        self.init(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: 1)
    }
}

extension EnvironmentValues {
    /// The palette of the window (set by the app from the active theme).
    @Entry public var themePalette = ThemePalette.fallback
}
