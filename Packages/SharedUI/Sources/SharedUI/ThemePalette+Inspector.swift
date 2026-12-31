import SwiftUI
import ThemeKit

/// The right panel (`inspector.*`, docs/14): the tab that is chosen, on the Mac and the iPad, and the panel beside the
/// note on the iPad.
extension ThemePalette {
    /// The icon of the active tab and the tile under it.
    public struct InspectorTab: Equatable, Sendable {
        public let tile: Color
        public let icon: Color
        let iconRGBA: RGBA
    }

    /// Called on the palette of the panel. Without `inspector.tabActiveBg` it is the tile of a selected row.
    public var activeInspectorTab: InspectorTab {
        guard resolved.sets(.inspectorTabActiveBG) else {
            return InspectorTab(
                tile: accentSoft, icon: parts.inspectorTabIconActive, iconRGBA: members.inspectorTabIconActive)
        }
        let tile = resolved[.inspectorTabActiveBG]
        let icon = Self.resolveForeground(
            on: grounds.map { tile.composited(over: $0) },
            candidates: [resolved[.inspectorTabIconActive], members.text],
            minimum: Contrast.aaLargeText)
        return InspectorTab(tile: tile.color, icon: icon.color, iconRGBA: icon)
    }

    private static let inspectorTokens: [ColorToken] = [
        .inspectorBG, .inspectorBGEnd, .inspectorFG, .inspectorTabIcon, .inspectorTabIconActive, .inspectorTabActiveBG,
    ]

    /// The palette of the panel beside the note on the iPad; `nil` leaves it in the colors of the page.
    ///
    /// Themes of schema 1 set `inspector.*` for the Mac, when the iPad did not read it. They stay as they were.
    public var tabletInspector: ThemePalette? {
        guard schemaVersion >= 2, Self.inspectorTokens.contains(where: defined.contains) else { return nil }
        return scoped(to: .page).scoped(to: .inspector)
    }

    /// The color scheme for the controls of the system that lie on this palette: the one that reads on its background,
    /// whatever the appearance of the theme is.
    public var contentColorScheme: ColorScheme { Self.colorScheme(on: grounds) }

    /// The colors of the states that read on this palette, also when the theme sets none.
    public var readableStateColors: StateColors {
        StateColors(danger: dangerText, warning: warning, success: success)
    }
}
