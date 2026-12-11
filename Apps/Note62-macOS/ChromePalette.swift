import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The colors of the window around the editor (top bar, sidebar, tabs, status bar), taken from the tokens of the
/// active theme (docs/14) so that the window follows the theme, the accent and the dark appearance. The values
/// of the default theme are the ones of the design (docs/09).
struct ChromePalette: Equatable {
    /// The editor and the active tab.
    var background: Color
    /// The top bar and the sidebar.
    var chrome: Color
    var border: Color
    var text: Color
    var muted: Color
    /// Markers and chevrons.
    var faint: Color
    var accent: Color
    /// Background of the selected row and of chips.
    var accentSoft: Color
    /// Text on `accentSoft`.
    var accentText: Color
    /// The font of the window (`fonts.ui` of the theme): `system` or the name of an installed family.
    var uiFont: String
    /// Overdue tasks.
    var danger: Color
    var dangerText: Color
    /// The diff of a proposal of the agent (docs/09): added and removed lines.
    var addedBackground: Color
    var addedText: Color
    var removedBackground: Color
    var removedText: Color

    init(_ active: ActiveTheme) {
        let tokens =
            active.theme.resolved(active.appearance, accent: active.accent)
            ?? Theme.note62.resolved(.light, accent: active.accent) ?? Self.fallbackTokens
        background = tokens[.background].color
        chrome = tokens[.chrome].color
        border = tokens[.border].color
        text = tokens[.text].color
        muted = tokens[.textMuted].color
        faint = tokens[.syntaxMarker].color
        accent = tokens[.accent].color
        accentSoft = tokens[.dateBG].color
        accentText = tokens[.dateFG].color
        uiFont = active.theme.fonts.ui
        let dark = active.appearance == .dark
        danger = dark ? Color(red8: 0xF0, 0x6A, 0x5C) : Color(red8: 0xD9, 0x4A, 0x38)
        dangerText = dark ? Color(red8: 0xFF, 0x8A, 0x7A) : Color(red8: 0xB2, 0x38, 0x2A)
        addedBackground = dark ? Color(red8: 0x1B, 0x3A, 0x28) : Color(red8: 0xE9, 0xF7, 0xEE)
        addedText = dark ? Color(red8: 0x7D, 0xD9, 0x9E) : Color(red8: 0x1E, 0x6B, 0x3A)
        removedBackground = dark ? Color(red8: 0x45, 0x23, 0x23) : Color(red8: 0xFD, 0xEC, 0xEC)
        removedText = dark ? Color(red8: 0xFF, 0xA1, 0xA1) : Color(red8: 0x9B, 0x1C, 0x1C)
    }

    static let fallback = ChromePalette(
        ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))

    private static var fallbackTokens: ResolvedTokens {
        Theme.note62.resolved(.light) ?? { preconditionFailure("The built-in theme has no light appearance") }()
    }

    /// The font of the window at `size`: the one the theme names when the system has it, otherwise the system font.
    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        switch uiFont {
        case "system-mono": return .system(size: size, weight: weight, design: .monospaced)
        case "system-serif": return .system(size: size, weight: weight, design: .serif)
        case "system": return .system(size: size, weight: weight)
        default:
            let installed =
                NSFont(name: uiFont, size: size) != nil || NSFontManager.shared.availableFontFamilies.contains(uiFont)
            return installed ? .custom(uiFont, size: size).weight(weight) : .system(size: size, weight: weight)
        }
    }

    /// A hairline between the parts of the window.
    var hairline: Color { border }
    /// Hover background of buttons and rows.
    var hover: Color { text.opacity(0.06) }
    /// Field and segmented control backgrounds.
    var control: Color { text.opacity(0.08) }
}

extension Color {
    fileprivate init(red8 red: Int, _ green: Int, _ blue: Int) {
        self.init(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: 1)
    }
}

extension EnvironmentValues {
    @Entry var chrome = ChromePalette.fallback
}

extension View {
    /// The font of the window from the theme (`ChromePalette.font`).
    func chromeFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(ChromeFont(size: size, weight: weight))
    }
}

private struct ChromeFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content.font(chrome.font(size, weight))
    }
}
