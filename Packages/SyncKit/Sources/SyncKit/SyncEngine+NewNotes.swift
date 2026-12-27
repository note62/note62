import Foundation

extension SyncEngine {
    /// The one result of a Markdown note that is new on both sides, when only one makes sense (docs/06, "A note created
    /// on two devices"): the versions differ only in their IDs, or one is still the note as the app created it.
    /// `nil` leaves it a conflict.
    func mergedNewNote(_ path: String, local: Data, remote: Data) async throws -> Data? {
        guard let newNotes, state.entries[path] == nil, path.lowercased().hasSuffix(".md"),
            let localText = String(data: local, encoding: .utf8),
            let remoteText = String(data: remote, encoding: .utf8)
        else { return nil }
        // The text of the server's version stands when nothing is lost by it.
        let takesRemote: Bool
        // Byte for byte: `==` takes another normalization of the same letters for equal.
        if newNotes.withoutID(localText).utf8.elementsEqual(newNotes.withoutID(remoteText).utf8) {
            takesRemote = true
        } else if await newNotes.isUntouched(path, localText) {
            takesRemote = true
        } else if await newNotes.isUntouched(path, remoteText) {
            takesRemote = false
        } else {
            return nil
        }
        // The ID on the server always stays: a note there may link to it, also one that is not downloaded yet. The
        // local text therefore takes it over when it wins.
        var result = takesRemote ? remoteText : localText
        if !takesRemote, let kept = newNotes.id(remoteText), newNotes.id(localText) != kept {
            guard let rewritten = newNotes.withIDOf(localText, remoteText) else { return nil }
            result = rewritten
        }
        // So only the local ID can disappear; it was never on the server.
        if let lost = newNotes.id(localText), lost != newNotes.id(result), await newNotes.isLinked(path, lost) {
            return nil
        }
        // The replaced local file goes to the history with the write, as with any merge; the server's version that the
        // next upload replaces is put there here.
        if !takesRemote { try await history.preserve(path: path, data: remote, reason: .replacedByMerge) }
        return takesRemote ? remote : Data(result.utf8)
    }
}
