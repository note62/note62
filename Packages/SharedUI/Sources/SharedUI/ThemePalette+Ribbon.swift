import SwiftUI
import ThemeKit

/// The colors of the ribbon that are drawn without the tile of the active item: straight on the ribbon, where the text
/// of the tile need not read (dark text on a light tile over a dark ribbon). Called on the palette of the rail.
extension ThemePalette {
    /// The icon and the label of an item whose note is on screen, and of the active item with `ribbon.item: plain`.
    public var ribbonLit: Color { ribbonLitRGBA.color }

    /// The stripe of the active item with `ribbon.item: stripe`: the color of the tile where it stands out.
    public var ribbonStripe: Color { ribbonStripeRGBA.color }

    /// The lit item of the rail of the iPad, which has no tile. The rail has the palette of the part only over a
    /// gradient (of the sidebar or its own), otherwise the general one with its soft accent text.
    public var tabletRailLit: Color {
        hasSidebarGradient || hasGradient(in: .rail) ? ribbonLit : accentText
    }

    var ribbonLitRGBA: RGBA {
        ribbonForeground([members.accentText, resolved[.railActiveBG], members.accent])
    }

    var ribbonStripeRGBA: RGBA {
        ribbonForeground([resolved[.railActiveBG], members.accentText, members.accent])
    }

    private func ribbonForeground(_ candidates: [RGBA]) -> RGBA {
        Self.resolveForeground(
            on: gradientGrounds(of: .rail) ?? [base], candidates: candidates, minimum: Contrast.aaLargeText)
    }
}
