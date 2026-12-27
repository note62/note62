extension VaultSession {
    /// The number of notes of the vault from the index, one query; nil until the index is ready.
    public func indexedNoteCount() async -> Int? {
        guard let index else { return nil }
        return try? await index.noteCount()
    }
}
