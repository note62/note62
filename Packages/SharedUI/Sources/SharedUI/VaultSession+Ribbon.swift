import Foundation
import LockKit
import VaultKit

// What the ribbon marks as being on screen (docs/09, #1208): the icon of a note button is lit while the active tab
// shows its note, however it was opened.

extension VaultSession {
    /// True while the active tab shows the note of the Home button.
    public var isHomeNoteShown: Bool {
        guard let home = homeButtonPath else { return false }
        return isShownInActiveTab(home)
    }

    /// True while the active tab shows the daily note of today (locked or not).
    public var isTodaysNoteShown: Bool {
        // Read so that an observer asks again when the day changes: `now` itself is not observed.
        _ = dayRevision
        guard dailyNotesEnabled else { return false }
        let path = DailyNote.path(for: now(), settings: settings)
        return isShownInActiveTab(path) || isShownInActiveTab(path + "." + LockedFile.pathExtension)
    }

    private func isShownInActiveTab(_ path: String) -> Bool {
        // A file from outside the vault and the preview of an attachment cover the note of the tab.
        guard externalFile == nil, openAttachmentPath == nil, let shown = openNotePath else { return false }
        // Compared as the tabs compare: names that differ in case only may be two notes.
        return VaultPath.normalized(shown) == VaultPath.normalized(path)
    }
}
