#if canImport(SwiftUI)
import SwiftUI

/// The colors of the texts and marks of a state (an error, a warning, a success): the ones of the system, or the
/// `state.*` tokens of a theme that sets them (docs/14). This file and `EditorStyle.stateColor` are the only places
/// that name the colors of the system; `scripts/check-state-colors.sh` guards it.
public struct StateColors: Equatable, Sendable {
    public var danger: Color
    public var warning: Color
    public var success: Color

    public static let system = StateColors(danger: .red, warning: .orange, success: .green)

    public init(danger: Color, warning: Color, success: Color) {
        self.danger = danger
        self.warning = warning
        self.success = success
    }

    /// The colors from the tokens alone, for a view of the editor on the background of the page.
    public init(_ tokens: ResolvedTokens) {
        func color(_ token: ColorToken, or system: Color) -> Color {
            tokens.sets(token) ? tokens[token].color : system
        }
        self.init(
            danger: color(.stateDangerText, or: color(.stateDanger, or: Self.system.danger)),
            warning: color(.stateWarning, or: Self.system.warning),
            success: color(.stateSuccess, or: Self.system.success))
    }
}

extension EnvironmentValues {
    /// The colors of the states in this part of the window. They come with its palette.
    @Entry public var stateColors = StateColors.system
}

/// A color of a state as a style, so that a view needs no palette for it: `.foregroundStyle(.stateDanger)`.
public struct StateStyle: ShapeStyle {
    let color: KeyPath<StateColors, Color> & Sendable
    var opacity = 1.0

    public func resolve(in environment: EnvironmentValues) -> Color {
        let color = environment.stateColors[keyPath: color]
        return opacity == 1 ? color : color.opacity(opacity)
    }

    /// The tint of a banner.
    public func opacity(_ opacity: Double) -> StateStyle {
        StateStyle(color: color, opacity: self.opacity * opacity)
    }
}

extension ShapeStyle where Self == StateStyle {
    public static var stateDanger: StateStyle { StateStyle(color: \.danger) }
    public static var stateWarning: StateStyle { StateStyle(color: \.warning) }
    public static var stateSuccess: StateStyle { StateStyle(color: \.success) }
}
#endif
