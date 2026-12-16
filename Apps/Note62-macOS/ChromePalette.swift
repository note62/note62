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

extension View {
    /// A surface that draws the opaque background of the page (a card, a field): the background and the palette of the
    /// page come together, so that the colors of its content are the ones made for that background, whatever part of
    /// the window it lies in. Only a surface that really draws the page background uses it; anything drawn straight
    /// onto the part (a row of the transcript, a translucent tint) keeps the palette of the part.
    func pageSurface<S: Shape>(in shape: S) -> some View {
        modifier(PageSurface(shape: shape))
    }
}

private struct PageSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        let page = chrome.scoped(to: .page)
        return
            content
            .environment(\.chrome, page)
            .background(page.background, in: shape)
    }
}

private struct ChromeArea: ViewModifier {
    let area: ChromePalette.Area
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content.environment(\.chrome, chrome.scoped(to: area))
    }
}
