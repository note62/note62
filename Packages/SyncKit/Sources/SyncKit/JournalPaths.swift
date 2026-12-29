/// The marks of the journals (ADR 0015): `.note62/journals/<name>.json`, plain names only. The local store hands
/// them to the engine whether lock support is on or not.
enum JournalPaths {
    static let folder = ".note62/journals/"

    static func isMark(_ path: String) -> Bool {
        path.hasPrefix(folder) && LockJournalPaths.isPlainJSONName(path.dropFirst(folder.count))
    }
}

extension SyncEngine {
    /// `ordered` with the marks of deleted journals at the end: until its files are in the trash the folder stays a
    /// journal, here and on the server, and what goes to the trash keeps the mark (`JournalStore.keepForTrash`).
    func placingLeavingMarksLast(_ ordered: [String]) -> [String] {
        let leaving = Set(
            ordered.filter {
                JournalPaths.isMark($0) && state.entries[$0] != nil
                    && (localInfos[$0] == nil || remoteView.entries[$0] == nil)
            })
        return leaving.isEmpty ? ordered : ordered.filter { !leaving.contains($0) } + ordered.filter(leaving.contains)
    }
}
