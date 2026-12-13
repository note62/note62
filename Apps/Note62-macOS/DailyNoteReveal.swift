import Foundation
import SharedUI

extension DailyNoteCommand {
    /// Opens the daily note and shows it among the files, whatever started the command (ribbon, menu, palette).
    ///
    /// The note is a file: the sidebar goes to the files and shows where it is, so that the ribbon does not keep
    /// marking the section the user has just left. The section is the stored one of the main window.
    @MainActor func performAndReveal(in session: VaultSession) async {
        let path: String? =
            switch self {
            case .today: await session.openDailyNote()
            case .previousDay: await session.openAdjacentDailyNote(-1)
            case .nextDay: await session.openAdjacentDailyNote(1)
            }
        guard let path else { return }
        UserDefaults.standard.set(SidebarSection.files.rawValue, forKey: SidebarSection.storageKey)
        session.reveal(path)
    }
}
