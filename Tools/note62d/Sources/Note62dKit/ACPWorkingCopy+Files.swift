import Foundation
import MCPKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What a look at the copy found: the files, and the folders that could not be read (what is in them is unknown).
struct ACPScan: Sendable {
    var files: [String: ACPCopyFile] = [:]
    var unreadable: [String] = []
}

/// A file of the working copy read safely, and what is known of it before the read.
struct ACPFileRead: Sendable {
    var data: Data
    var file: ACPCopyFile
}

// MARK: Ownership and removal

extension ACPWorkingCopy {
    static let lockName = ".lock"

    /// Holds a lock on a file of the session folder for as long as the copy exists. The lock is what says the copy is
    /// in use: it is released by the system when the process ends, however it ends, and a restarted server (in a
    /// container it is the same process number every time) tells the copies of the dead one by it.
    func takeLock() throws {
        let path = directory.appendingPathComponent(Self.lockName).path
        let descriptor = open(path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ACPSnapshotError.unreadable }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            throw code == ENOLCK ? ACPSnapshotError.locksUnsupported : ACPSnapshotError.unreadable
        }
        lockDescriptor = descriptor
    }

    /// Removes the copy (everything of the session) and gives up the lock. Folders the agent made unreadable or
    /// read-only are made accessible first. Returns false when something is left; the next start of the server removes
    /// it (the lock is released all the same).
    @discardableResult
    func remove() -> Bool {
        let removed = Self.removeTree(directory)
        if lockDescriptor >= 0 {
            close(lockDescriptor)
            lockDescriptor = -1
        }
        return removed
    }

    /// `rm -r` that first gives the owner every right on the folders (an agent leaves read-only trees behind, as the
    /// cache of Go modules does). Links are removed, never followed.
    static func removeTree(_ url: URL) -> Bool {
        func open(_ folder: String) {
            var info = stat()
            guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
            _ = chmod(folder, (info.st_mode & 0o7777) | 0o700)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                open(folder + "/" + name)
            }
        }
        open(url.path)
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil
        }
    }

    /// Removes the session folders nobody holds the lock of any more (a crash, a kill or a restart leaves them
    /// behind). A folder without the lock file is a session that died while it was being made, and is removed when it
    /// is older than a minute.
    static func removeStale(in workDirectory: URL) -> (removed: Int, failed: Int) {
        var removed = 0
        var failed = 0
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDirectory.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            let folder = workDirectory.appendingPathComponent(name)
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            let descriptor = open(
                folder.appendingPathComponent(lockName).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if descriptor >= 0 {
                defer { close(descriptor) }
                guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { continue }  // in use
            } else if Date().timeIntervalSince1970 - Double(ACPCopyFile(info).changed) / 1e9 < 60 {
                continue
            }
            if removeTree(folder) { removed += 1 } else { failed += 1 }
        }
        return (removed, failed)
    }
}

// MARK: Reading the copy

extension ACPWorkingCopy {
    /// The content of a regular file (not a link, not a special file), nil when it is none, cannot be read or is
    /// longer than `limit`. Used for files whose place nobody else can change (the vault, the copy being made).
    static func contents(of url: URL, limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) <= limit else {
            return nil
        }
        return readBounded(handle, limit: limit)
    }

    /// At most `limit` bytes of the file; nil when there is more (a file can grow while it is read, and a sparse file
    /// is as long as the agent says, so the size seen first proves nothing). Never holds more than `limit + 1` bytes.
    static func readBounded(_ handle: FileHandle, limit: Int) -> Data? {
        let chunk: Data?
        do { chunk = try handle.read(upToCount: limit == Int.max ? limit : limit + 1) } catch { return nil }
        let data = chunk ?? Data()  // nil at the end of an empty file
        return data.count <= limit ? data : nil
    }

    static func fileInfo(_ url: URL) -> ACPCopyFile? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return ACPCopyFile(info)
    }

    /// The folder of the copy that `path` is in, opened from the one before it without following a link; nil when
    /// one of them is missing or something else. The caller closes it.
    func openFolder(of path: String) -> Int32? {
        var current = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { return nil }
        for part in VaultPath.components(path).dropLast() {
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            guard next >= 0 else { return nil }
            current = next
        }
        return current
    }

    /// Reads a file of the copy that the agent may be changing the folders of at this very moment: every folder of the
    /// path is opened from the one before it without following a link, so a folder the agent replaced by a link is
    /// refused, not followed. The file must be a regular file with no other name (a hard link would be a file of the
    /// vault or of anything else), on the device of the copy. It is opened without blocking, so a pipe put in its
    /// place cannot hold the session. What is known of the file (size and change time) is taken from the open
    /// descriptor before the read, so a change after it is seen at the next look.
    func readFile(_ path: String, limit: Int) -> ACPFileRead? {
        guard let name = VaultPath.components(path).last, let folder = openFolder(of: path) else { return nil }
        defer { close(folder) }
        let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_dev == device, Int(info.st_size) <= limit
        else {
            close(descriptor)
            return nil
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let data = Self.readBounded(handle, limit: limit) else { return nil }
        return ACPFileRead(data: data, file: ACPCopyFile(info))
    }

    /// The files of the copy, or only those at and below `path`, without looking at the rest. Names are matched as
    /// the tools match them; a link put in the place of a folder leads nowhere.
    func scan(at path: String = "") -> ACPScan {
        var result = ACPScan()
        func kind(_ url: URL, _ path: String, _ info: inout stat) -> mode_t? {
            guard lstat(url.path, &info) == 0 else {
                if errno != ENOENT { result.unreadable.append(path) }  // gone while looking is no error
                return nil
            }
            return info.st_mode & S_IFMT
        }
        func names(_ folder: URL, _ path: String) -> [String] {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                result.unreadable.append(path.isEmpty ? "." : path)
                return []
            }
            return names
        }
        func visit(_ url: URL, _ path: String) {
            var info = stat()
            switch kind(url, path, &info) {
            case S_IFDIR:
                for name in names(url, path) { visit(url.appendingPathComponent(name), VaultPath.join(path, name)) }
            case S_IFREG:
                let file = ACPCopyFile(info)
                // One note in two folders (or files) that differ only in the Unicode form, which a volume like the ones
                // of Linux keeps apart: the path is the same key, and the one written last is what the agent means.
                if let other = result.files.index(forKey: path) {
                    guard result.files[other].value.changed < file.changed else { return }
                    result.files.remove(at: other)  // the key goes too: it has the spelling of the other file
                }
                result.files[path] = file
            default: return
            }
        }
        var found = [(url: workspace, path: "")]
        for part in VaultPath.components(path) {
            let key = NoteAccess.key(part)
            found = found.flatMap { folder -> [(url: URL, path: String)] in
                var info = stat()
                guard kind(folder.url, folder.path, &info) == S_IFDIR else { return [] }
                return names(folder.url, folder.path).filter { NoteAccess.key($0) == key }.map {
                    (folder.url.appendingPathComponent($0), VaultPath.join(folder.path, $0))
                }
            }
        }
        for start in found {
            if start.path.isEmpty {
                for name in names(start.url, "") { visit(start.url.appendingPathComponent(name), name) }
            } else {
                visit(start.url, start.path)
            }
        }
        return result
    }

    /// True only when the file is certainly gone: every folder above it is still a folder (not a link or a file put in
    /// its place) and the last look finds nothing (`ENOENT`), or a folder above it is gone.
    func isAbsent(_ path: String) -> Bool {
        let parts = VaultPath.components(path)
        var current = workspace.path
        for (index, part) in parts.enumerated() {
            current += "/" + part
            var info = stat()
            if lstat(current, &info) != 0 { return errno == ENOENT }
            if index < parts.count - 1, info.st_mode & S_IFMT != S_IFDIR { return false }
        }
        return false
    }
}
