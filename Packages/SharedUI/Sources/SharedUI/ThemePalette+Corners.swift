import SwiftUI
import ThemeKit

/// The radii of the theme (`style.corners`, docs/14), under the names the views use.
extension ThemePalette {
    /// A radius that is `standard` points without a value in the theme.
    public func radius(_ standard: CGFloat) -> CGFloat { style.corners.radius(standard) }

    /// The rounded rectangle of a surface, a row, a field or a card.
    public func rect(_ standard: CGFloat) -> RoundedRectangle { style.corners.rect(standard) }
}
