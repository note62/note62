import SwiftUI
import ThemeKit

/// The background of a row of a list: the selected one in the shape the theme chooses (`style.selection`, docs/14),
/// the one under the pointer in the hover color. Every list with a selection draws it with this view.
public struct RowTile: View {
    /// The width of the stripe at the leading edge.
    static let stripeWidth: CGFloat = 3

    private let isSelected: Bool
    private let isHovered: Bool
    private let palette: ThemePalette
    private let radius: CGFloat
    private let inset: CGFloat
    private let selection: Color?

    /// - Parameters:
    ///   - inset: the space between the row and the edge of the panel, which `full` runs over.
    ///   - selection: the color of the selected row when it is not the soft accent.
    public init(
        isSelected: Bool, isHovered: Bool = false, palette: ThemePalette, radius: CGFloat = 6, inset: CGFloat = 6,
        selection: Color? = nil
    ) {
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.palette = palette
        self.radius = radius
        self.inset = inset
        self.selection = selection
    }

    private var fill: Color {
        isSelected ? selection ?? palette.accentSoft : (isHovered ? palette.hover : .clear)
    }

    public var body: some View {
        switch palette.style.selection {
        case .stripe where isSelected:
            UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius)
                .fill(fill)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(selection == nil ? palette.selectionStripe : palette.accent)
                        .frame(width: Self.stripeWidth)
                }
        case .tile, .stripe: RoundedRectangle(cornerRadius: radius).fill(fill)
        case .full: Rectangle().fill(fill).padding(.horizontal, -inset)
        }
    }
}
