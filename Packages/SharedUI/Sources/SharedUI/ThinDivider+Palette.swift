import SwiftUI
import ThemeKit

extension ThinDivider {
    /// The divider in the theme's `divider` token of `palette` (docs/09, #944): the same color in every part.
    public init(_ axis: Axis = .horizontal, palette: ThemePalette) {
        self.init(axis, color: palette.divider)
    }
}
