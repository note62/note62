import Foundation
import SharedUI

extension VaultSession {
    /// The Home button of the ribbon: opens the home note and shows it among the files, as the daily note does
    /// (``DailyNoteCommand/performAndReveal(in:)``). A sidebar the user has hidden stays hidden.
    @MainActor @discardableResult func openHomeNoteAndReveal() -> Bool {
        guard let path = openHomeNote() else { return false }
        UserDefaults.standard.set(SidebarSection.files.rawValue, forKey: SidebarSection.storageKey)
        reveal(path)
        return true
    }
}

extension DailyNoteCommand {
    /// Opens the daily note and shows it among the files, whatever started the command (ribbon, menu, palette).
    ///
    /// The note is a file: the sidebar goes to the files and shows where it is, so that the ribbon does not keep
    /// marking the section the user has just left. The section is the stored one of the main window.
    ///
    /// Returns whether a note was opened. A sidebar the user has hidden stays hidden.
    @MainActor @discardableResult func performAndReveal(in session: VaultSession) async -> Bool {
        let path: String? =
            switch self {
            case .today: await session.openDailyNote()
            case .previousDay: await session.openAdjacentDailyNote(-1)
            case .nextDay: await session.openAdjacentDailyNote(1)
            }
        guard let path else { return false }
        UserDefaults.standard.set(SidebarSection.files.rawValue, forKey: SidebarSection.storageKey)
        session.reveal(path)
        return true
    }
}
