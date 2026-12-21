import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension DAVStore {
    /// A folder's entry with its version that follows every change below it (see ``FolderVersions``); a file's entry
    /// is as it is. Taken before the content of the folder is read, never after: a client that gets a version older
    /// than the content it then reads only looks again, one that got a newer version could overlook a change.
    func versioned(_ entry: Entry, _ parts: [String]) -> Entry {
        guard entry.isDirectory else { return entry }
        var result = entry
        result.etag = folderVersions.etag(of: parts, own: String(entry.etag.dropFirst().dropLast()))
        return result
    }

    /// A change made by somebody else, as the watcher of the vault reported it (`subtree`: it says only that something
    /// below changed). A path that is a file changes the folders above it; anything else (a folder, something gone, a
    /// report that does not say) everything below it too.
    func recordExternalChange(_ path: String, subtree: Bool = false) {
        guard let parts = Self.components(of: path), !parts.isEmpty else { return }
        var info = stat()
        let isFile = !subtree && lstat(url(of: parts).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        folderVersions.record(!isFile, parts)
    }
}

extension DAVStore {
    /// Deletes the folder only when it is empty, in one step with the check (`rmdir`): a file anybody put into it
    /// meanwhile stays, and so does a file in the folder's place (#1017).
    func removeEmptyFolder(_ url: URL, isDirectory: Bool) throws {
        guard isDirectory else { throw Failure.preconditionFailed }
        guard rmdir(url.path) == 0 else {
            if [ENOTEMPTY, EEXIST, ENOTDIR].contains(errno) { throw Failure.preconditionFailed }
            throw Failure.io("delete")
        }
        syncFolder(url.deletingLastPathComponent())
    }
}

extension FolderVersions {
    /// Records the change of a folder (with everything in it) or of a file.
    func record(_ isFolder: Bool, _ parts: [String]) {
        if isFolder { changed(subtree: parts) } else { changed(file: parts) }
    }
}
