import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Files that hold secrets or the digests of them (the token store, the secret of the first token): they are made
/// with the rights `0600` from the first moment (no window in which another user could read them), written whole and
/// synced before they take their place, and a change is done under a lock so that two runs of `note62d tokens` do not
/// overwrite one another.
enum SecretFile {
    private static func failure(_ what: String, _ path: String) -> ConfigurationError {
        ConfigurationError("\(what) \(path): \(String(cString: strerror(errno))).")
    }

    /// Writes `data` to a new temporary file next to `url` (`O_EXCL`, `0600`), syncs it, and puts it in place: by
    /// `rename` over the old file (`replacing`), or, when the file must not exist yet, by `link` that never overwrites.
    static func write(_ data: Data, to url: URL, replacing: Bool) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure("Cannot create", temporary.path) }
        var placed = false
        defer { if !placed || !replacing { unlink(temporary.path) } }
        do {
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let written = Foundation.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw failure("Cannot write", temporary.path) }
                    offset += written
                }
            }
            guard fsync(descriptor) == 0 else { throw failure("Cannot sync", temporary.path) }
        } catch {
            close(descriptor)
            throw error
        }
        close(descriptor)
        if replacing {
            guard rename(temporary.path, url.path) == 0 else { throw failure("Cannot replace", url.path) }
        } else {
            guard link(temporary.path, url.path) == 0 else {
                throw errno == EEXIST
                    ? ConfigurationError("\(url.path) exists already and is not overwritten.")
                    : failure("Cannot create", url.path)
            }
        }
        placed = true
        let folder = open(directory.path, O_RDONLY | O_CLOEXEC)
        if folder >= 0 {
            fsync(folder)
            close(folder)
        }
    }

    /// Runs `body` while holding an exclusive lock on `lockFile` (made when needed).
    static func withLock<T>(_ lockFile: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: lockFile.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure("Cannot open the lock", lockFile.path) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw failure("Cannot lock", lockFile.path) }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
