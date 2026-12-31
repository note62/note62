#if canImport(SwiftUI)
import SwiftUI

/// The one divider of the app (docs/09, #944): a line of one device pixel (`1 / displayScale`) in the theme's
/// `divider` token, horizontal or vertical. Every line between parts of a window, rows of a panel or cells of a
/// grid is this view; the system divider or a hand drawn 1 pt frame is not used (a source test guards it). The
/// palette of the app gives the color (`ThinDivider(_:palette:)` in SharedUI); a view below it passes the color of
/// the theme it has.
public struct ThinDivider: View {
    public enum Axis: Sendable {
        /// A line across: it fills the width it is offered.
        case horizontal
        /// A line from top to bottom: it fills the height it is offered.
        case vertical
    }

    private let axis: Axis
    private let color: Color
    private let thickness: CGFloat?
    @Environment(\.displayScale) private var displayScale

    /// - Parameter thickness: in points; one device pixel without it.
    public init(_ axis: Axis = .horizontal, color: Color, thickness: CGFloat? = nil) {
        self.axis = axis
        self.color = color
        self.thickness = thickness
    }

    /// The thickness of the line on a screen of `displayScale`: one device pixel, never more than 1 pt.
    public static func thickness(displayScale: CGFloat) -> CGFloat {
        1 / max(displayScale, 1)
    }

    public var body: some View {
        let thickness = thickness ?? Self.thickness(displayScale: displayScale)
        Rectangle()
            .fill(color)
            .frame(width: axis == .vertical ? thickness : nil, height: axis == .horizontal ? thickness : nil)
            .accessibilityHidden(true)
    }
}
#endif
