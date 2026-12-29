/// The marks of the journals (ADR 0015): `.note62/journals/<name>.json`, plain names only. The local store hands
/// them to the engine whether lock support is on or not.
enum JournalPaths {
    static let folder = ".note62/journals/"

    static func isMark(_ path: String) -> Bool {
        path.hasPrefix(folder) && LockJournalPaths.isPlainJSONName(path.dropFirst(folder.count))
    }
}
