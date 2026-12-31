import SwiftUI

/// The one scale of the radii (`style.corners`, docs/14). A view names the radius it has in the look `standard` and
/// draws what the theme makes of it. `scripts/check-corners.sh` finds a radius that goes around the scale.
extension ThemeStyle.Corners {
    /// What a radius is multiplied by.
    public var scale: Double {
        switch self {
        case .square: 0
        case .small: 0.5
        case .standard: 1
        case .round: 1.6
        }
    }

    /// The radius in this look, for one that is `standard` points today.
    public func radius(_ standard: CGFloat) -> CGFloat { standard * scale }

    /// The radius of a shape that is drawn by hand: never more than half of its shorter side. The shapes of SwiftUI
    /// and the style sheet of the preview limit it themselves.
    public func radius(_ standard: CGFloat, in size: CGSize) -> CGFloat {
        min(radius(standard), size.width / 2, size.height / 2)
    }

    /// The rounded rectangle of a surface, a row, a field or a card.
    public func rect(_ standard: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius(standard), style: .continuous)
    }
}

extension RoundedRectangle {
    /// A check box, or a mark of a day or a week that is one. It keeps its shape in every theme, or it would be taken
    /// for a circle, which means another kind of task.
    public static func checkBox(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}
