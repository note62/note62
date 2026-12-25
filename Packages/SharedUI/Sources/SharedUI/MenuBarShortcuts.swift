import Foundation

/// The global shortcuts of the menu bar icon (docs/09, "Ikona v menubaru"). Pure, so they
/// are tested without windows; `Note62-macOS` registers and draws them.
extension CaptureDesk {
    /// What a global shortcut does.
    public enum GlobalAction: String, CaseIterable, Sendable {
        case quickNote, newTask, newNote, today, search

        /// The key in `UserDefaults`; absent means the default, an empty string means off.
        public var storageKey: String {
            switch self {
            case .quickNote: CaptureDesk.shortcutKey
            case .newTask: "menuBarTaskShortcut"
            case .newNote: "menuBarNewNoteShortcut"
            case .today: "menuBarTodayShortcut"
            case .search: "menuBarSearchShortcut"
            }
        }

        public var defaultShortcut: Shortcut? {
            switch self {
            case .quickNote: .standard
            case .newTask: Shortcut(keyCode: 17, modifiers: Shortcut.command | Shortcut.option)
            case .newNote, .today, .search: nil
            }
        }
    }

    /// The shortcut of `action`: what is stored, `nil` when it is off (cleared) or unreadable, the default when
    /// nothing is stored. A default that another action already holds by the user's choice is not taken.
    public static func storedShortcut(
        _ defaults: UserDefaults = .standard, for action: GlobalAction = .quickNote
    ) -> Shortcut? {
        if let value = defaults.string(forKey: action.storageKey) { return Shortcut(stored: value) }
        guard let standard = action.defaultShortcut else { return nil }
        let taken = GlobalAction.allCases.contains { other in
            other != action && defaults.string(forKey: other.storageKey).flatMap(Shortcut.init(stored:)) == standard
        }
        return taken ? nil : standard
    }

    /// The other action that already uses `shortcut`, so it cannot be given to `action`.
    public static func action(
        using shortcut: Shortcut, besides action: GlobalAction, in defaults: UserDefaults = .standard
    ) -> GlobalAction? {
        GlobalAction.allCases.first { $0 != action && storedShortcut(defaults, for: $0) == shortcut }
    }

    /// The shortcuts to register: none without the icon, and none for today's note while daily notes are off.
    public static func globalShortcuts(
        _ defaults: UserDefaults = .standard, dailyNotesEnabled: Bool
    ) -> [GlobalAction: Shortcut] {
        guard isIconEnabled(defaults) else { return [:] }
        var shortcuts: [GlobalAction: Shortcut] = [:]
        for action in GlobalAction.allCases where action != .today || dailyNotesEnabled {
            shortcuts[action] = storedShortcut(defaults, for: action)
        }
        return shortcuts
    }
}
