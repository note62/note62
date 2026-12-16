import SharedUI
import SwiftUI

/// The colors of the window around the editor: the palette shared with iOS (`ThemePalette`, docs/09).
typealias ChromePalette = ThemePalette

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

extension View {
    /// The palette of a part of the window (docs/14): the colors of its tokens instead of the general ones.
    func chromeArea(_ area: ChromePalette.Area) -> some View {
        modifier(ChromeArea(area: area))
    }
}

private struct ChromeArea: ViewModifier {
    let area: ChromePalette.Area
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content.environment(\.chrome, chrome.scoped(to: area))
    }
}
