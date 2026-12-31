import SwiftUI
import ThemeKit

/// The gradient of the sidebar (`sidebar.bgEnd`, docs/14): the rail, the sidebar with its header and footer and the
/// top bar over them are painted with one vertical gradient. Parts of the same height that start at the same top
/// draw the same colors on every line, so there is no seam between them. The rail and the right panel may have a
/// gradient of their own (`rail.bgEnd`, `inspector.bgEnd`).
extension ThemePalette {
    /// What the background of a part is painted with.
    public enum AreaFill: Equatable, Sendable {
        case solid(Color)
        case gradient(top: Color, bottom: Color)
        /// Nothing: what lies under the part shows through.
        case clear

        public var style: AnyShapeStyle {
            switch self {
            case .solid(let color): AnyShapeStyle(color)
            case .gradient(let top, let bottom):
                AnyShapeStyle(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            case .clear: AnyShapeStyle(Color.clear)
            }
        }
    }

    /// The fill of `area`, called on the palette of that part (``scoped(to:over:)``).
    ///
    /// - Parameter parent: the palette of what the part lies in. The top bar lies in the rail or the sidebar: where
    ///   that one paints the gradient, the bar paints nothing over it.
    public func fill(of area: Area, inside parent: ThemePalette) -> AreaFill {
        guard let windowArea = area.windowArea, let ends = resolved.gradientColors(of: windowArea) else {
            return .solid(areaBackground)
        }
        // Over a part with a color or a gradient of its own the bar is the top of the gradient of the sidebar.
        if area == .toolbar {
            // Both ends: a ribbon may start at the color of the sidebar and end elsewhere.
            let continues = parent.base == ends.top && parent.paintedGrounds.last == ends.bottom
            return continues ? .clear : .solid(areaBackground)
        }
        return .gradient(top: ends.top.color, bottom: ends.bottom.color)
    }

    /// Whether the theme paints the sidebar with a gradient at all.
    public var hasSidebarGradient: Bool { resolved.gradientAreas.contains(.sidebar) }

    /// Whether the theme paints `area` with a gradient, the one of the sidebar or its own.
    public func hasGradient(in area: Area) -> Bool { paintsGradient(in: area) }

    /// The color a view inside a part paints: nothing where the part paints the gradient behind it.
    public func underGradient(_ color: Color) -> Color { paintsGradient ? .clear : color }

    /// Whether the part of this palette fills its whole height with the gradient.
    func paintsGradient(in area: Area) -> Bool {
        guard area != .toolbar, let windowArea = area.windowArea else { return false }
        return resolved.gradientAreas.contains(windowArea)
    }

    /// The colors that lie under the content of this palette: its own gradient, or its one background.
    var grounds: [RGBA] { paintedGrounds.isEmpty ? [base] : paintedGrounds }

    /// The colors `area` is painted with when it fills its height with the gradient, else `nil`.
    func gradientGrounds(of area: Area) -> [RGBA]? {
        guard paintsGradient(in: area), let windowArea = area.windowArea else { return nil }
        return resolved.backgrounds(of: windowArea)
    }

    /// The tag and the priority of a task are drawn straight on the row (the tasks in the column of the iPad): over
    /// a gradient they have to hold on it, not on the page.
    mutating func adaptTaskColors(to area: Area) {
        guard let grounds = gradientGrounds(of: area) else { return }
        members.tag = Self.resolveForeground(on: grounds, candidates: [members.tag, members.text])
        members.priority = Self.resolveForeground(on: grounds, candidates: [members.priority, members.text])
        tag = members.tag.color
        priority = members.priority.color
    }

    /// The color the foregrounds of `area` are chosen against: along a gradient the one where `foreground` reads
    /// worst.
    func hardestBackground(of area: Area, for foreground: RGBA, else background: RGBA) -> RGBA {
        guard let windowArea = area.windowArea, resolved.gradientAreas.contains(windowArea) else { return background }
        func ratio(_ base: RGBA) -> Double {
            Contrast.ratio(foreground: foreground, background: base, over: base)
        }
        return resolved.backgrounds(of: windowArea).min { ratio($0) < ratio($1) } ?? background
    }
}
