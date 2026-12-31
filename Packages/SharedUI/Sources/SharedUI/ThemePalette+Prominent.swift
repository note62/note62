import SwiftUI
import ThemeKit

// The prominent color, the overdue pair and the shapes of buttons and chips (docs/14). A theme that sets none of them
// gets what each place had before.

extension ThemePalette {
    /// A fill with the label drawn on it.
    public struct Pair: Equatable, Sendable {
        public let fill: Color
        public let label: Color
        let fillRGBA: RGBA
        let labelRGBA: RGBA

        /// `label` when it reads on the fill as it is drawn over `base`, else black or white.
        init(_ fill: RGBA, label: RGBA, over base: RGBA) {
            fillRGBA = fill.composited(over: base)
            labelRGBA = ThemePalette.resolveForeground(on: fillRGBA, candidates: [label])
            self.fill = fillRGBA.color
            self.label = labelRGBA.color
        }
    }

    /// The prominent color of the theme on the background of this palette; `nil` when the theme does not set it.
    public var prominent: Pair? {
        guard resolved.sets(.prominentBG) || resolved.sets(.prominentFG) else { return nil }
        return Pair(resolved[.prominentBG], label: resolved[.prominentFG], over: base)
    }

    /// The button for a new note or a new task, when the theme fills it (`newButton: filled`).
    public var newButton: Pair? {
        guard style.newButton == .filled else { return nil }
        return Pair(resolved[.prominentBG], label: resolved[.prominentFG], over: base)
    }

    /// The pair of an overdue date in a list; `nil` when the theme does not set it (the date keeps the danger tint).
    public var overdueChip: Pair? {
        guard resolved.sets(.overdueBG) || resolved.sets(.overdueFG) else { return nil }
        return overdue
    }

    /// The pair of the "N overdue" badge.
    var overdue: Pair { Pair(resolved[.overdueBG], label: resolved[.overdueFG], over: base) }

    /// The look of the "N overdue" badge, for the environment of a part of the window.
    public var overdueBadge: OverdueBadgeLook { OverdueBadgeLook(pair: overdue, radius: chipRadius(5)) }

    /// The colors of the texts and marks of a state on this background: the ones of the system, as before, until the
    /// theme sets `state.*`.
    public var stateColors: StateColors {
        let system = StateColors.system
        let hasDanger = resolved.sets(.stateDangerText) || resolved.sets(.stateDanger)
        return StateColors(
            danger: hasDanger ? members.dangerText.color : system.danger,
            warning: resolved.sets(.stateWarning) ? members.warning.color : system.warning,
            success: resolved.sets(.stateSuccess) ? members.success.color : system.success)
    }

    /// The fill of a soft button: `control.bg` of the theme when the text of this part reads on it, else a tint of the
    /// text.
    var softButton: Color {
        guard resolved.sets(.controlBG) else { return control }
        let fill = resolved[.controlBG].composited(over: base)
        return Contrast.ratio(members.text, fill) >= Contrast.aaNormalText ? fill.color : control
    }

    /// The corner of a chip that has `radius` by itself: a theme may make all of them capsules (a radius larger than
    /// half of the height is one).
    public func chipRadius(_ radius: CGFloat) -> CGFloat { style.chips == .capsule ? 100 : self.radius(radius) }

    /// The shape of a chip that is `radius` points without a value in the theme.
    public func chipRect(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: chipRadius(radius), style: .continuous)
    }
}

/// A button for a new note or a new task as the theme wants it: its icon on the prominent color, or as its neighbors
/// (`plain`).
public struct NewButtonIcon<Plain: View>: View {
    private let pair: ThemePalette.Pair?
    private let size: CGFloat
    private let shape: RoundedRectangle
    private let icon: AnyView
    private let plain: Plain
    @Environment(\.isEnabled) private var isEnabled

    public init(
        _ palette: ThemePalette, size: CGFloat, radius: CGFloat, icon: some View, @ViewBuilder plain: () -> Plain
    ) {
        pair = palette.newButton
        self.size = size
        shape = palette.rect(radius)
        self.icon = AnyView(icon)
        self.plain = plain()
    }

    public var body: some View {
        if let pair {
            icon
                .foregroundStyle(pair.label)
                .frame(width: size, height: size)
                .background(pair.fill, in: shape)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        } else {
            plain
        }
    }
}
