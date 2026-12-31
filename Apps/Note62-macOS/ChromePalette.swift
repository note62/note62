import SharedUI
import SwiftUI
import ThemeKit

/// The colors of the window around the editor: the palette shared with iOS (`ThemePalette`, docs/09).
typealias ChromePalette = ThemePalette

extension EnvironmentValues {
    @Entry private var chromePalette = ChromePalette.fallback

    /// The palette of this part of the window. The shared views that have no palette of their own (`OverdueBadge`, the
    /// colors of the states) get theirs with it, wherever it is set.
    var chrome: ChromePalette {
        get { chromePalette }
        set {
            chromePalette = newValue
            overdueBadge = newValue.overdueBadge
            stateColors = newValue.stateColors
            formFieldLook = newValue.formField
        }
    }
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
    ///
    /// A surface that fills itself with a color of its own (`surface`: `agent.composerBg`, `diff.removedBg`) gets the
    /// palette worked out for that color, not the page palette, so its text reads on it.
    func pageSurface<S: Shape>(in shape: S, surface: ColorToken? = nil) -> some View {
        modifier(PageSurface(shape: shape, surface: surface))
    }
}

extension View {
    /// The controls of the system (a text field, a toggle, a plain text) have no palette of their own: they take the
    /// text and the accent of the palette. One place for the part, the surface and the popover.
    func systemControlColors(of palette: ChromePalette) -> some View {
        foregroundStyle(palette.text).tint(palette.accent)
    }
}

extension View {
    /// A tinted surface (a card, a badge, a banner): the tint is composed over the background it lies in, drawn once
    /// here, and the content gets the palette worked out for that color. No view mixes such a color by hand.
    func tintedSurface<S: Shape>(in shape: S, _ tint: ChromePalette.Tint, alpha: Double? = nil) -> some View {
        modifier(TintedSurface(shape: shape, tint: tint, alpha: alpha))
    }
}

private struct TintedSurface<S: Shape>: ViewModifier {
    let shape: S
    let tint: ChromePalette.Tint
    let alpha: Double?
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        let palette = chrome.onTint(tint, alpha: alpha)
        return
            content
            .environment(\.chrome, palette)
            .systemControlColors(of: palette)
            .background(palette.background, in: shape)
    }
}

private struct PageSurface<S: Shape>: ViewModifier {
    let shape: S
    let surface: ColorToken?
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        let page = surface.map { chrome.onSurface($0) } ?? chrome.scoped(to: .page)
        return
            content
            .environment(\.chrome, page)
            .systemControlColors(of: page)
            .background(page.background, in: shape)
    }
}

private struct ChromeArea: ViewModifier {
    let area: ChromePalette.Area
    @Environment(\.chrome) private var chrome
    @Environment(\.windowPalettes) private var palettes

    func body(content: Content) -> some View {
        // The top bar lies inside the rail and the sidebar, which are parts themselves: its palette comes from the
        // frame of the window, not from the palette of the part around it.
        let source = area == .toolbar ? palettes.frame : chrome
        let scoped = source.scoped(to: area)
        // A part the theme leaves alone keeps the colors of the system as before; one it colors gets its own.
        // With a gradient in the sidebar the rail and the sidebar paint it, and the top bar shows it through.
        let painted = scoped.fill(of: area, inside: chrome)
        // The gradient of a panel may go on under the status bar, then it is painted behind the panel and the bar.
        let runsUnder = source.gradientRunsUnderStatusBar(area, look: source.style.statusBar)
        let fill = runsUnder ? AnyShapeStyle(.clear) : painted.style
        let under = Rectangle().fill(painted.style).padding(.bottom, -WindowStatusBar.height).allowsHitTesting(false)
        if source.isColored(area) {
            content.environment(\.chrome, scoped).systemControlColors(of: scoped).background(fill)
                .background { if runsUnder { under } }
        } else {
            content.environment(\.chrome, scoped).background(fill)
                .background { if runsUnder { under } }
        }
    }
}
