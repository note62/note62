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
