/// What the app of the iPhone and the iPad offers for searching the open note (docs/03, "Hledání v poznámce"). A
/// locked note is not open, so it has nothing to ask about.
public enum NoteFindOffer: Equatable, Sendable {
    case nothing
    /// Searching only: the preview, or an editor that does not accept changes.
    case search
    case searchAndReplace

    /// - Parameters:
    ///   - shown: the mode on screen; side by side the editor is searched.
    ///   - hasConflict: the file changed under unsaved text, and the user has not decided yet.
    ///   - canReplace: the editor shows the text and accepts changes.
    public static func offer(shown: ViewMode, hasConflict: Bool, canReplace: Bool) -> NoteFindOffer {
        if hasConflict { return .nothing }
        return shown != .preview && canReplace ? .searchAndReplace : .search
    }
}
