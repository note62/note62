import SharedUI
import SwiftUI
import ThemeKit

// The gradient of the sidebar (`sidebar.bgEnd`, docs/14) on the phone and the tablet, and the one of the rail of the
// tablet (`rail.bgEnd`). A theme without them keeps the colors the screens always had.

/// The column beside the rail on the iPad. Both fill the height of the screen, so each paints the whole gradient and
/// there is no seam between them (`TabletRailBackground`).
private struct SidebarPartBackground: ViewModifier {
    let area: ThemePalette.Area
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let gradient = palette.hasSidebarGradient || palette.hasGradient(in: area)
        let part = gradient ? palette.scoped(to: area) : palette
        let fill = gradient ? part.fill(of: area, inside: palette) : .solid(palette.chrome)
        content
            .environment(\.themePalette, part)
            .background(fill.style, ignoresSafeAreaEdges: .all)
    }
}

/// The page of a navigation stack in the column: transparent over a gradient, so that the gradient of the column
/// shows through; the background of the system otherwise.
private struct ClearPageOverGradient: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content.containerBackground(
            palette.hasSidebarGradient ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.background), for: .navigation)
    }
}

/// The first screen of the phone, the folders: the gradient fills the page, under the bar as well. The rows are
/// transparent and their colors are the ones of the sidebar, which hold at both ends.
private struct PhoneFoldersBackground: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let gradient = palette.hasSidebarGradient
        let part = gradient ? palette.scoped(to: .sidebar) : palette
        let fill = gradient ? part.fill(of: .sidebar, inside: palette).style : AnyShapeStyle(.background)
        content
            .environment(\.themePalette, part)
            .containerBackground(fill, for: .navigation)
    }
}

extension View {
    func sidebarPartBackground(_ area: ThemePalette.Area) -> some View {
        modifier(SidebarPartBackground(area: area))
    }

    func clearPageOverGradient() -> some View { modifier(ClearPageOverGradient()) }

    func phoneFoldersBackground() -> some View { modifier(PhoneFoldersBackground()) }
}
