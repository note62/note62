import SwiftUI
import ThemeKit

/// The colors of the window under the icon in the menu bar (#1331, docs/09): the palette of the left panel, with its
/// gradient or on the color of the theme for this window (`menuWindow.bg`), and one for the boxes in it (the note, the
/// new task, the field of the search).
public struct MenuWindowPalettes: Equatable, Sendable {
    /// Everything that lies straight on the window: the palette of the sidebar.
    public let window: ThemePalette
    /// What lies in a box. ``ThemePalette/areaBackground`` is the color of the box.
    public let box: ThemePalette
    /// What the whole window is painted with, from its top to its bottom.
    public let fill: ThemePalette.AreaFill
    /// The same color as ``box`` paints, for the editor, which draws outside SwiftUI.
    public var boxRGBA: RGBA { box.base }

    /// How much the box differs from the window at least.
    static let boxMinimum = 1.03

    public init(_ active: ActiveTheme) {
        let app = ThemePalette(active).withMenuWindowAsSidebar()
        let sidebar = app.scoped(to: .sidebar)
        window = sidebar.keepingCheckBoxes(of: app)
        fill = sidebar.fill(of: .sidebar, inside: app)
        box = sidebar.boxPalette()
    }
}

extension ThemePalette {
    /// The heading of a part of the menu bar window: the accent, so that it stands out from the rows under it (#1356),
    /// in a shade that reads as small text on the whole window.
    public var menuWindowHeading: Color { menuWindowHeadingRGBA.color }
    var menuWindowHeadingRGBA: RGBA {
        Self.readableAccent(
            members.accent, over: gradientGrounds(of: .sidebar) ?? [base], atLeast: Contrast.aaNormalText,
            else: members.text)
    }

    /// The line between two parts of the menu bar window (#1356). The parts have no other edge there, so it is stronger
    /// than the divider of the main window.
    public var menuWindowDivider: Color { menuWindowDividerRGBA.color }
    var menuWindowDividerRGBA: RGBA { members.text.withAlpha(0.25) }

    /// With `menuWindow.bg` in the theme the sidebar of this palette is that window, so that every color of it is chosen
    /// on the color that is really there.
    fileprivate func withMenuWindowAsSidebar() -> ThemePalette {
        guard defined.contains(.menuWindowBG) else { return self }
        var palette = self
        palette.resolved = resolved.withMenuWindowAsSidebar
        palette.areas = Areas(palette.resolved)
        palette.defined.insert(.sidebarBG)
        return palette
    }

    /// The outline of a check box is `faint`. A theme that leaves the sidebar alone keeps its faint marker on a
    /// chrome that may be much darker than the page; there the muted color outlines the box.
    fileprivate func keepingCheckBoxes(of page: ThemePalette) -> ThemePalette {
        let grounds = gradientGrounds(of: .sidebar) ?? [base]
        let asOnThePage = Contrast.ratio(page.members.faint, page.base) * 0.9
        let needed = paintsGradient ? Contrast.aaLargeText : min(asOnThePage, Contrast.aaLargeText)
        guard Self.worstRatio(members.faint, on: grounds) < needed else { return self }
        var palette = self
        palette.members.faint = members.muted
        palette.faint = muted
        return palette
    }

    /// The palette of a box of the menu bar window, on the palette of the sidebar: the colors of the page with the
    /// foregrounds that hold on the color of the box.
    fileprivate func boxPalette() -> ThemePalette {
        let page = scoped(to: .page)
        let found = page.foregrounds(onOpaque: resolved[.menuWindowBox].composited(over: base), ownHover: true)
        var palette = page
        palette.apply(found)
        palette.background = found.background.color
        palette.base = found.background
        palette.origin = .palette(page)
        palette = palette.resolvingTiles(for: .page)
        palette.origin = .palette(page)
        return palette
    }
}
