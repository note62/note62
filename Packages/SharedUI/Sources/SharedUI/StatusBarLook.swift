import SwiftUI
import ThemeKit

/// How a theme draws the status bar of the Mac (`style.statusBar`, docs/09 and docs/14): one band under the whole
/// window, one beside the ribbon, or a part under each panel in the colors of that panel. What the bar shows is the
/// same in all of them.
extension ThemeStyle.StatusBar {
    /// Whether the ribbon is one shape from the top to the bottom edge and the bar starts beside it.
    public var ribbonReachesBottom: Bool { self != .full }
}

extension StatusBarPart {
    /// The part of the window whose colors this one has in the look `panels`.
    public var area: ThemePalette.Area {
        switch self {
        case .vault: .sidebar
        case .content: .noteBar
        case .agent: .inspector
        }
    }
}

extension ThemePalette {
    /// Whether the gradient of a panel goes on under the status bar. Beside a ribbon that reaches the bottom edge the
    /// left panel must end its gradient there too, or the two would differ on every line. In the look `panels` the
    /// parts of the bar show the gradient of their panel.
    public func gradientRunsUnderStatusBar(_ area: Area, look: ThemeStyle.StatusBar) -> Bool {
        guard let windowArea = area.windowArea, resolved.gradientAreas.contains(windowArea) else { return false }
        switch area {
        case .sidebar: return look.ribbonReachesBottom
        case .inspector: return look == .panels
        default: return false
        }
    }

    /// What the part of the status bar with this palette is painted with in the look `panels`: the color of its panel,
    /// or nothing where the gradient of the panel goes on under it.
    public func statusBarFill(of part: StatusBarPart) -> AreaFill {
        gradientRunsUnderStatusBar(part.area, look: .panels) ? .clear : .solid(areaBackground)
    }

    /// The palette of a panel for the part of the status bar under it. The bar writes in the muted color, which a panel
    /// may keep for icons only (3 : 1): a text that would not read gets the color of the path (the bar of the note) or
    /// of the text of the panel. What can be clicked draws its text in `statusBarIcon`, so that is the same color.
    func forStatusBar(_ part: StatusBarPart) -> ThemePalette {
        var palette = self
        // The middle may lie on the page of another appearance, which only its own palette knows; it has no gradient.
        let panel = part == .content ? nil : part.area.windowArea
        let grounds = panel.map { resolved.backgrounds(of: $0) } ?? [base]
        let wanted = part == .content ? members.noteBarText : members.muted
        let holds = Self.worstRatio(wanted, on: grounds) >= Contrast.aaNormalText
        palette.members.muted = holds ? wanted : members.text
        palette.muted = palette.members.muted.color
        palette.members.statusBarIcon = palette.members.muted
        palette.parts.statusBarIcon = palette.muted
        return palette
    }
}
