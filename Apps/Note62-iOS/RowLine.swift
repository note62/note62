import SharedUI
import SwiftUI
import ThemeKit

extension View {
    /// The line under a row of a list, drawn by the row itself: a `List` keeps the first `listRowSeparatorTint` of a
    /// row, so a change of the appearance or of the theme would leave the old color (#1336). The row is transparent
    /// unless it has a `fill`; the line starts `leading` from its left edge and ends at the right one.
    func rowLine(leading: CGFloat, fill: Color = .clear) -> some View {
        modifier(RowLine(leading: leading, fill: fill))
    }
}

private struct RowLine: ViewModifier {
    let leading: CGFloat
    let fill: Color
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .listRowSeparator(.hidden)
            .listRowBackground(
                fill.overlay(alignment: .bottom) {
                    ThinDivider(color: palette.border).padding(.leading, leading)
                })
    }
}
