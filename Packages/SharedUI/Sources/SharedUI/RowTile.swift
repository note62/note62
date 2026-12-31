import SwiftUI
import ThemeKit

/// The background of a row of a list: the selected one in the shape the theme chooses (`style.selection`, docs/14),
/// the one under the pointer in the hover color. Every list with a selection draws it with this view.
public struct RowTile: View {
    /// A selected row that is not the soft accent: the color it is filled with and the one it lies on.
    public struct Fill {
        let color: Color
        let ground: Color

        public init(_ color: Color, over ground: Color) {
            self.color = color
            self.ground = ground
        }
    }

    /// The width of the stripe at the leading edge.
    static let stripeWidth: CGFloat = 3

    private let isSelected: Bool
    private let isHovered: Bool
    private let palette: ThemePalette
    private let radius: CGFloat
    private let inset: CGFloat
    private let selection: Fill?
    @Environment(\.self) private var environment

    /// - Parameters:
    ///   - inset: the space between the row and the edge of the panel, which `full` runs over.
    ///   - selection: the color of the selected row when it is not the soft accent.
    public init(
        isSelected: Bool, isHovered: Bool = false, palette: ThemePalette, radius: CGFloat = 6, inset: CGFloat = 6,
        selection: Fill? = nil
    ) {
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.palette = palette
        self.radius = radius
        self.inset = inset
        self.selection = selection
    }

    private var fill: Color {
        isSelected ? selection?.color ?? palette.accentSoft : (isHovered ? palette.hover : .clear)
    }

    /// The stripe shows on the color the row really has.
    private var stripe: Color {
        guard let selection else { return palette.selectionStripe }
        let ground = RGBA(selection.ground.resolve(in: environment))
        let tile = RGBA(selection.color.resolve(in: environment)).composited(over: ground)
        return palette.selectionStripeRGBA(on: [tile], else: palette.members.text).color
    }

    public var body: some View {
        switch palette.style.selection {
        case .stripe where isSelected:
            UnevenRoundedRectangle(
                bottomTrailingRadius: palette.radius(radius), topTrailingRadius: palette.radius(radius)
            )
            .fill(fill)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(stripe)
                    .frame(width: Self.stripeWidth)
            }
        case .tile, .stripe: palette.rect(radius).fill(fill)
        case .full: Rectangle().fill(fill).padding(.horizontal, -inset)
        }
    }
}

extension RGBA {
    fileprivate init(_ color: Color.Resolved) {
        self.init(
            red: Double(color.red), green: Double(color.green), blue: Double(color.blue),
            alpha: Double(color.opacity))
    }
}
