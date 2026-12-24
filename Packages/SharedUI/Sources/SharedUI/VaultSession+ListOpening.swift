import VaultKit

/// What the session looked like before a list opened a note (`VaultSession.beginListOpening`).
public struct ListOpening {
    fileprivate let openCount: Int
    /// The note on screen beside the list: tapping it again opens nothing.
    fileprivate let shownPath: String?
}

/// A note opened from a list (docs/09). On the phone the note stays open in the session after going back to the list,
/// so tapping it again must count as opening it, or "Open Notes In" would be ignored.
extension VaultSession {
    /// Opens a note of a list with `open`.
    /// - Parameters:
    ///   - path: The note of the tapped row.
    ///   - besideList: The note column is on screen next to the list (a wide window).
    public func openFromList(_ path: String, besideList: Bool, _ open: () -> Void) {
        let opening = beginListOpening(besideList: besideList)
        open()
        endListOpening(opening, of: path)
    }

    /// The first half of `openFromList`, for an opening that takes its time (the daily note, a search result).
    public func beginListOpening(besideList: Bool) -> ListOpening {
        // A view of the session covers the note column: the note under it is not on screen.
        let isShown = besideList && openView == nil && taskView == nil
        return ListOpening(openCount: noteOpenCount, shownPath: isShown ? openNotePath : nil)
    }

    /// Counts the note at `path` as opened when the session did not (it already had it open). Nothing is counted when
    /// the row opened no note (a file for Quick Look, a tab of the phone that is not on screen any more).
    public func endListOpening(_ opening: ListOpening, of path: String) {
        let wanted = VaultPath.normalized(path)
        guard noteOpenCount == opening.openCount, openNotePath.map(VaultPath.normalized) == wanted,
            opening.shownPath.map(VaultPath.normalized) != wanted
        else { return }
        noteOpenCount += 1
    }
}
