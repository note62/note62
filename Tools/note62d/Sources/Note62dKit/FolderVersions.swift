import Foundation

/// The version (ETag) of a folder that follows every change below it (docs/13, "ETag složky je hluboký"), so that a
/// client can skip a subfolder whose version it has seen. It is kept up to date as changes happen and never computed
/// by walking the tree: a change costs one update of every folder on its way up, a question costs a few lookups.
///
/// A folder's number is the largest of the numbers of the changes made at or below it (`stamps`), of the changes that
/// replaced its whole content or that of a folder above it (`marks`: a folder created, deleted, moved or one that a
/// change was reported for without saying where), and of `floor` (a change that cannot be placed: everything changed).
/// The numbers only grow and every change takes a new one, so the number of a folder never comes back to a value it
/// had before, whatever happened to the folder in between (deleted and made again, replaced by a move).
///
/// What is handed out is `<run>-<number>-<own version>`. The run is new for every start of the server, so a number
/// from before a restart (the numbers start again) is never equal to one after it: a client sees every folder as
/// changed once, which costs one full listing. The own version is the one of the folder itself on disk (its size, time
/// and inode): a change of its direct entries that nobody reported still changes it.
///
/// Changes made by this server are recorded in the same step that makes them, before the request is answered. Changes
/// made by others (another program, the sync of a file manager) are known only as far as the watcher of the vault
/// reports them (``DAVStore/recordExternalChange(_:subtree:)``). Until the watcher is following the vault (and while it
/// is not, after a failure) no version is trusted: every question gets a new one, so no client can take a folder for
/// unchanged. A limit on what is remembered ends with "everything changed" instead of forgetting a single change.
final class FolderVersions: @unchecked Sendable {
    /// More entries than this are replaced by one "everything changed".
    static let capacity = 200_000

    private let lock = NSLock()
    private let run: String
    private var generation: UInt64 = 0
    private var floor: UInt64 = 0
    private var stamps: [String: UInt64] = [:]
    private var marks: [String: UInt64] = [:]
    private var following = false

    /// - Parameter run: tells this start of the server from the others (a fresh one unless a test names it).
    init(run: String = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")) {
        self.run = String(run.prefix(16))
    }

    // MARK: Asking

    /// The version of the folder at `parts` for a folder whose own version on disk is `own` (without quotes).
    func etag(of parts: [String], own: String) -> String {
        let keys = parts.map(DAVStore.key)
        lock.lock()
        defer { lock.unlock() }
        let number: UInt64
        if following {
            number = current(of: keys)
        } else {
            // Not followed: a new number every time, so that nothing is ever equal to what was seen.
            generation += 1
            number = generation
        }
        return "\"\(run)-\(String(number, radix: 16))-\(own)\""
    }

    private func current(of keys: [String]) -> UInt64 {
        var number = max(floor, stamps[keys.joined(separator: "/")] ?? 0, marks[""] ?? 0)
        var prefix = ""
        for key in keys {
            prefix = prefix.isEmpty ? key : prefix + "/" + key
            number = max(number, marks[prefix] ?? 0)
        }
        return number
    }

    // MARK: Changing

    /// Is the vault followed, so that the versions can be trusted? Any change of this, in either direction, counts as
    /// a change of everything: what happened while nobody was following is not known.
    func setFollowing(_ value: Bool) {
        lock.lock()
        let changed = following != value
        following = value
        lock.unlock()
        if changed { changedEverything() }
    }

    /// A file was written, replaced or deleted at `parts`: every folder above it changed.
    func changed(file parts: [String]) {
        advance(parts, subtree: false)
    }

    /// Something changed at `parts` that can reach everything below it too (a folder made, deleted, moved or replaced;
    /// a change reported for a folder): the folder and everything under it, and every folder above, changed.
    func changed(subtree parts: [String]) {
        advance(parts, subtree: true)
    }

    /// A change that cannot be placed (events may have been lost, an agent wrote somewhere): everything changed.
    func changedEverything() {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        floor = generation
        stamps.removeAll()
        marks.removeAll()
    }

    private func advance(_ parts: [String], subtree: Bool) {
        let keys = parts.map(DAVStore.key)
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        stamps[""] = generation
        var prefix = ""
        for key in keys.dropLast() {
            prefix = prefix.isEmpty ? key : prefix + "/" + key
            stamps[prefix] = generation
        }
        if subtree { marks[keys.joined(separator: "/")] = generation }
        if stamps.count + marks.count > Self.capacity {
            floor = generation
            stamps.removeAll()
            marks.removeAll()
        }
    }
}
