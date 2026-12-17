/// When the "About Note62" window closes by itself (docs/09). Pure decisions, so they are tested without a GUI; the
/// window only feeds them with the key code and the state of the window.
public enum AboutDismissal {
    /// The key code of Escape.
    public static let escapeKeyCode: UInt16 = 53

    /// Escape closes the window.
    public static func closes(onKeyCode keyCode: UInt16) -> Bool {
        keyCode == escapeKeyCode
    }

    /// Losing the key state (a click outside the window) closes the window, unless it is already closing.
    public static func closesOnResignKey(isVisible: Bool) -> Bool {
        isVisible
    }
}
