import SwiftUI
import ThemeKit

/// The tile behind an item of the ribbon and of the rail of the iPad, in the shape the theme chooses
/// (`style.ribbon.item`, docs/14): with `full` from edge to edge and with square corners, otherwise rounded.
public struct RibbonTile: View {
    private let fill: Color
    private let palette: ThemePalette
    private let radius: CGFloat
    private let inset: CGFloat

    /// - Parameter inset: the space between the item and the edge of the ribbon, which `full` runs over.
    public init(_ fill: Color, palette: ThemePalette, radius: CGFloat, inset: CGFloat) {
        self.fill = fill
        self.palette = palette
        self.radius = radius
        self.inset = inset
    }

    public var body: some View {
        if palette.style.ribbon.item == .full {
            Rectangle().fill(fill).padding(.horizontal, -inset)
        } else {
            palette.rect(radius).fill(fill)
        }
    }
}
