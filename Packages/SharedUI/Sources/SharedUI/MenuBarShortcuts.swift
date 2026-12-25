import Foundation

/// The global shortcuts of the menu bar icon and the ones its menu shows (docs/09, "Ikona v menubaru"). Pure, so they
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

    /// What the key `keyCode` (with Shift or without) writes in the layout of the keyboard in use; `nil` if unknown.
    public typealias LayoutSign = (_ keyCode: Int, _ shift: Bool) -> String?

    /// The shortcut the menu of the icon shows beside an entry: the global one when set, else the one of the app
    /// (⌘N, ⌘D) unless a global one already uses it. "Add Task…" has only the global one. A global shortcut is a
    /// physical key, so its sign is that of the layout in use now (`layoutSign`); the ones of the app are characters.
    public static func menuShortcut(
        for action: MenuAction, defaults: UserDefaults = .standard, dailyNotesEnabled: Bool,
        layoutSign: LayoutSign = { _, _ in nil }
    ) -> Shortcut? {
        func global(_ action: GlobalAction) -> Shortcut? {
            guard let stored = storedShortcut(defaults, for: action) else { return nil }
            let sign = layoutSign(stored.keyCode, stored.modifiers & Shortcut.shift != 0)
            return Shortcut(keyCode: stored.keyCode, modifiers: stored.modifiers, label: sign ?? stored.label)
        }
        func ofTheApp(_ shortcut: Shortcut, besides action: GlobalAction) -> Shortcut? {
            let taken = GlobalAction.allCases.contains { other in
                guard other != action, let used = global(other) else { return false }
                return used.modifiers == shortcut.modifiers && used.keyEquivalent == shortcut.keyEquivalent
            }
            return taken ? nil : shortcut
        }
        switch action {
        case .newNote:
            return global(.newNote)
                ?? ofTheApp(Shortcut(keyCode: 45, modifiers: Shortcut.command), besides: .newNote)
        case .addTask:
            return global(.newTask)
        case .openToday:
            guard dailyNotesEnabled else { return nil }
            return global(.today) ?? ofTheApp(Shortcut(keyCode: 2, modifiers: Shortcut.command), besides: .today)
        case .openRecent, .search, .openApp, .openSettings, .quit:
            return nil
        }
    }
}

extension CaptureDesk.Shortcut {
    /// The key codes of the keys a menu names by a control or function-key character, not by their sign.
    private static let menuCharacters: [Int: Int] = [
        36: 0x0D, 48: 0x09, 49: 0x20, 126: 0xF700, 125: 0xF701, 123: 0xF702, 124: 0xF703, 122: 0xF704,
        120: 0xF705, 99: 0xF706, 118: 0xF707, 96: 0xF708, 97: 0xF709, 98: 0xF70A, 100: 0xF70B, 101: 0xF70C,
        109: 0xF70D, 103: 0xF70E, 111: 0xF70F,
    ]

    /// The `keyEquivalent` of a menu item for this shortcut; `nil` for a key without a sign.
    public var keyEquivalent: String? {
        if let code = Self.menuCharacters[keyCode], let scalar = UnicodeScalar(code) {
            return String(Character(scalar))
        }
        // The sign as `display` writes it, without the modifiers.
        let sign = CaptureDesk.Shortcut(keyCode: keyCode, modifiers: 0, label: label).display()
        return sign.count == 1 ? sign.lowercased() : nil
    }
}
