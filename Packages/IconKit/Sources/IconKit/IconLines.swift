/// How thick the lines of the icons are: one choice for the whole app, made by the theme (`style.iconLines`, docs/14).
public enum IconLines: String, Sendable, CaseIterable {
    case thin
    /// The lines as Lucide draws them.
    case standard
    case bold

    /// The side of the grid the icons are drawn on.
    public static let grid = 24.0
    /// A thin line is never thinner than this many points, so that a small icon stays legible.
    static let thinnestLine = 0.75

    /// The width of a line on the grid of 24.
    var width: Double {
        switch self {
        case .thin: 1.5
        case .standard: 2
        case .bold: 2.5
        }
    }

    /// The width of a line on the grid in an icon of `side` points: thin lines of a small icon get thicker, at most as
    /// thick as the standard ones.
    public func width(side: Double) -> Double {
        guard self == .thin, side > 0 else { return width }
        return min(Self.standard.width, max(width, Self.thinnestLine * Self.grid / side))
    }

    /// Increase Contrast never makes the lines thinner than the standard ones.
    public func legible(increasedContrast: Bool) -> IconLines {
        increasedContrast && self == .thin ? .standard : self
    }
}
