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
        // The server's version stands when nothing is lost by it, so that the devices settle on one ID.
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
        let (kept, replaced) = takesRemote ? (remoteText, localText) : (localText, remoteText)
        if let lost = newNotes.id(replaced), lost != newNotes.id(kept), await newNotes.isLinked(path, lost) {
            return nil
        }
        // The replaced local file goes to the history with the write, as with any merge; the server's version that the
        // next upload replaces is put there here.
        if !takesRemote { try await history.preserve(path: path, data: remote, reason: .replacedByMerge) }
        return takesRemote ? remote : local
    }
}
