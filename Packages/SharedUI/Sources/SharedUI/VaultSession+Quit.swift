import VaultKit

// Quitting with typed text that cannot be written.

extension VaultSession {
    /// Names of the notes with typed text that quitting would lose (see `OpenNote.textWouldBeLostOnQuit`). Writes what
    /// can be written first.
    public func notesAtRiskOnQuit() -> [String] {
        ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
            .filter { $0.textWouldBeLostOnQuit() }
            .map { VaultPath.name(of: $0.path) }
    }
}
