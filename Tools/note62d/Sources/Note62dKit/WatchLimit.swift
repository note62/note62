import Foundation

/// The limit of file watches (docs/13, "Velký vault"). On Linux every folder of a vault takes one inotify watch
/// from `fs.inotify.max_user_watches`, a limit shared by everything the user runs. A vault with more folders than
/// that leaves no room for the rest; instead of losing changes it is read now and then (polling), and the log and the
/// metrics say so.
enum WatchLimit {
    enum Decision: Equatable {
        case events
        /// The vault would take more than half of the watches; `folders` is a count that stops at the limit.
        case polling(folders: Int, limit: Int)
    }

    /// What the server does for a vault of `folders` folders under `limit` watches (nil: no such limit, as on macOS).
    static func decide(folders: Int, limit: Int?) -> Decision {
        guard let limit, limit > 0 else { return .events }
        return folders * 2 > limit ? .polling(folders: folders, limit: limit) : .events
    }

    /// The watch limit of the user (Linux), nil elsewhere or when it cannot be read.
    static func inotifyLimit() -> Int? {
        #if os(Linux)
        guard let text = try? String(contentsOfFile: "/proc/sys/fs/inotify/max_user_watches", encoding: .utf8) else {
            return nil
        }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        #else
        return nil
        #endif
    }

    /// Counts the folders under a vault (links are not followed), up to `cap`: more than that is already decided.
    static func countFolders(under root: URL, cap: Int) -> Int {
        var count = 0
        var pending = [root]
        let manager = FileManager.default
        while let folder = pending.popLast(), count < cap {
            guard
                let entries = try? manager.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            else { continue }
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                count += 1
                if count >= cap { break }
                pending.append(entry)
            }
        }
        return count
    }

    /// The decision for a vault folder, looking at the disk only when there is a limit to look against.
    static func decide(vaultRoot: URL, limit: Int? = inotifyLimit()) -> Decision {
        guard let limit, limit > 0 else { return .events }
        return decide(folders: countFolders(under: vaultRoot, cap: limit / 2 + 1), limit: limit)
    }
}
