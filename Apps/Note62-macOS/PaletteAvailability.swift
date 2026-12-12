import SharedUI

extension PaletteCommand {
    /// The commands of the daily notes. Without daily notes ("Don't use" for the role Journal, docs/01) there are
    /// none, so the palette does not offer them.
    @MainActor static func dailyNotes(_ session: VaultSession) -> [PaletteCommand] {
        guard session.dailyNotesEnabled else { return [] }
        return [
            PaletteCommand(id: "today", title: String(localized: "Today"), shortcut: "⌘D") {
                Task { await session.openDailyNote() }
            },
            PaletteCommand(id: "previousDay", title: String(localized: "Previous Day"), shortcut: "⌥⌘←") {
                Task { await session.openAdjacentDailyNote(-1) }
            },
            PaletteCommand(id: "nextDay", title: String(localized: "Next Day"), shortcut: "⌥⌘→") {
                Task { await session.openAdjacentDailyNote(1) }
            },
        ]
    }
}
