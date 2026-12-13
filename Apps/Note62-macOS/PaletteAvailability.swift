import SharedUI

extension PaletteCommand {
    /// The commands of the daily notes. Without daily notes ("Don't use" for the role Journal, docs/01) there are
    /// none, so the palette does not offer them.
    @MainActor static func dailyNotes(_ session: VaultSession) -> [PaletteCommand] {
        session.dailyNoteCommands.map { command in
            switch command {
            case .today:
                PaletteCommand(id: "today", title: String(localized: "Today"), shortcut: "⌘D") {
                    Task { await command.performAndReveal(in: session) }
                }
            case .previousDay:
                PaletteCommand(id: "previousDay", title: String(localized: "Previous Day"), shortcut: "⌥⌘←") {
                    Task { await command.performAndReveal(in: session) }
                }
            case .nextDay:
                PaletteCommand(id: "nextDay", title: String(localized: "Next Day"), shortcut: "⌥⌘→") {
                    Task { await command.performAndReveal(in: session) }
                }
            }
        }
    }
}
