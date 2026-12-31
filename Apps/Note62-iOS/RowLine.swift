import SharedUI
import SwiftUI
import ThemeKit

extension View {
    /// The line under a row of a list, drawn by the row itself: a `List` keeps the first `listRowSeparatorTint` of a
    /// row, so a change of the appearance or of the theme would leave the old color (#1336). The row is transparent
    /// unless it is selected; the line starts `leading` from its left edge and ends at the right one.
    func rowLine(leading: CGFloat, isSelected: Bool = false) -> some View {
        modifier(RowLine(leading: leading, isSelected: isSelected))
    }
}

private struct RowLine: ViewModifier {
    let leading: CGFloat
    let isSelected: Bool
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(
                // The row goes from edge to edge, so its tile has no corners.
                RowTile(isSelected: isSelected, palette: palette, radius: 0, inset: 0).overlay(alignment: .bottom) {
                    ThinDivider(color: palette.border).padding(.leading, leading)
                })
    }
}
