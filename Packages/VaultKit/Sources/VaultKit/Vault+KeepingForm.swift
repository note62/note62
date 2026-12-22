import Foundation

extension Vault {
    /// Like ``replaceNote(_:at:ifUnchangedFrom:)``, for a text that is stored as a whole (normalized): the note keeps
    /// the BOM and the line endings it has (``NoteText/stored(_:like:)``). The form is taken from the very file that
    /// is replaced, in the same read the check uses. The end of the file follows ``NoteText/stored(_:like:)``.
    public func replaceNoteKeepingForm(_ text: String, at path: String, ifUnchangedFrom expected: String) throws {
        try lockGate.write(to: path) { try replaceNoteKeepingFormUngated(text, at: path, ifUnchangedFrom: expected) }
    }

    func replaceNoteKeepingFormUngated(
        _ text: String, at path: String, ifUnchangedFrom expected: String
    ) throws {
        let url = try url(for: path)
        try requireDownloaded(path)
        let parts = try VaultPath.validatedComponents(path)
        let directory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(directory) }
        let normalized = NoteText.normalized(text, at: path)
        let wantedBytes = Array(NoteText.normalized(expected, at: path).utf8)
        let wantedData = Data(wantedBytes)
        let target = AtomicFile.ReplaceTarget(
            directory: directory, name: parts[parts.count - 1], path: path, hookKey: url.path)
        // A writer that changes only the form of the file (BOM, line endings) between the read and the publication
        // makes one round conflict; the next round reads and keeps the newer form. A real change conflicts again.
        var attempt = 0
        while true {
            do {
                try AtomicFile.replaceIfUnchanged(
                    in: target,
                    matches: { data in
                        data == wantedData
                            || NoteText.decode(data).map { Array(NoteText.normalized($0, at: path).utf8) }
                                == wantedBytes
                    },
                    replacement: { NoteText.stored(text, like: $0, at: path) })
                break
            } catch VaultError.conflict where attempt < 2 {
                attempt += 1
            }
        }
        ownWrites.record(normalized, at: path)
    }
}
