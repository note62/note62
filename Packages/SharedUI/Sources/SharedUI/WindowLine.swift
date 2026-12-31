import SwiftUI
import ThemeKit

/// A line between the parts of the window (docs/09): beside the ribbon and the panels, under the bars, over the status
/// bar and the footers. The theme chooses how it is drawn (`style.lines`, docs/14). The lines inside a part (of a
/// table, a grid, a list, a dialog) are `ThinDivider`, which no theme takes away.
public struct WindowLine: View {
    private let axis: ThinDivider.Axis
    private let color: Color
    private let lines: ThemeStyle.Lines
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    /// - Parameter lines: the lines of the window when `palette` belongs to a surface with a theme of its own.
    public init(_ axis: ThinDivider.Axis = .horizontal, palette: ThemePalette, lines: ThemeStyle.Lines? = nil) {
        self.axis = axis
        color = palette.divider
        self.lines = lines ?? palette.style.lines
    }

    /// The thickness in points, 0 for no line. Increase Contrast draws the lines a theme leaves out.
    public static func thickness(
        _ lines: ThemeStyle.Lines, increasedContrast: Bool, displayScale: CGFloat
    ) -> CGFloat {
        switch lines {
        case .none: increasedContrast ? ThinDivider.thickness(displayScale: displayScale) : 0
        case .hairline: ThinDivider.thickness(displayScale: displayScale)
        case .strong: 1
        }
    }

    public var body: some View {
        ThinDivider(
            axis, color: color,
            thickness: Self.thickness(
                lines, increasedContrast: contrast == .increased, displayScale: displayScale))
    }
}
