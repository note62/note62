import Foundation

/// What the keyboard does in the floating panels of the main window (quick open, vault search, command palette).
/// The decisions are here, without a window, so a test can say that the field takes the keyboard when the panel
/// opens and that Esc closes it (#677).
public enum PaletteKeyboard {
    public enum Key: Equatable, Sendable {
        case up
        case down
        case escape
        /// ⌘Return; plain Return goes through the `onSubmit` of the field.
        case commandReturn
    }

    public enum Action: Equatable, Sendable {
        case move(Int)
        case submitAlternate
        case close
    }

    /// The action of a key; `nil` when the panel leaves the key to the field (⌘Return where there is no alternative).
    public static func action(for key: Key, hasAlternate: Bool) -> Action? {
        switch key {
        case .up: .move(-1)
        case .down: .move(1)
        case .escape: .close
        case .commandReturn: hasAlternate ? .submitAlternate : nil
        }
    }

    /// Waits (milliseconds) before the retries to give the field the keyboard (the first try runs at once). The panel comes on screen with a
    /// transition and the editor holds the keyboard until then, so the first try may find no field yet.
    public static let focusRetryDelays: [Int] = [0, 30, 80, 160, 320, 640]

    /// Esc closes the panel unless the field is in the middle of composing text (an input method uses Esc to cancel
    /// its own candidate); then the first Esc belongs to the input method.
    public static func escapeClosesPanel(isComposingText: Bool) -> Bool {
        !isComposingText
    }

    /// Whether another try is needed: the field has the keyboard when the field editor of the panel's field
    /// is the first responder.
    public static func needsAnotherTry(fieldHasKeyboard: Bool, attempt: Int) -> Bool {
        !fieldHasKeyboard && attempt < focusRetryDelays.count
    }
}
