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

    /// Writes all of `data` and syncs the file (the call is `write`, not the `Foundation` one with the same name).
    private static func writeAndSync(_ data: Data, descriptor: Int32, path: String) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                #if canImport(Darwin)
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                #else
                let written = Glibc.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                #endif
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw failure("Cannot write", path) }
                offset += written
            }
        }
        guard fsync(descriptor) == 0 else { throw failure("Cannot sync", path) }
    }

    /// Makes a new file (`O_EXCL`, `0600`), writes it and syncs it. The file is removed again when writing fails.
    private static func create(_ data: Data, at path: String, removeOnFailure: Bool) throws {
        let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw errno == EEXIST && removeOnFailure
                ? ConfigurationError("\(path) exists already and is not overwritten.") : failure("Cannot create", path)
        }
        do {
            try writeAndSync(data, descriptor: descriptor, path: path)
        } catch {
            close(descriptor)
            unlink(path)
            throw error
        }
        close(descriptor)
    }

    /// Writes `data` to a new temporary file next to `url` (`O_EXCL`, `0600`), syncs it, and puts it in place: by
    /// `rename` over the old file (`replacing`), or, when the file must not exist yet, by `link` that never
    /// overwrites. A file system that has no hard links (some network and container volumes) gets the file made in
    /// its place directly: it is still `O_EXCL` and `0600`, only not put in place in one step.
    static func write(_ data: Data, to url: URL, replacing: Bool) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try create(data, at: temporary.path, removeOnFailure: false)
        var placed = false
        defer { if !placed || !replacing { unlink(temporary.path) } }
        if replacing {
            guard rename(temporary.path, url.path) == 0 else { throw failure("Cannot replace", url.path) }
        } else if link(temporary.path, url.path) != 0 {
            let reason = errno
            switch reason {
            case EEXIST:
                throw ConfigurationError("\(url.path) exists already and is not overwritten.")
            case EPERM, ENOTSUP, EOPNOTSUPP:
                try create(data, at: url.path, removeOnFailure: true)
            default:
                errno = reason
                throw failure("Cannot create", url.path)
            }
        }
        placed = true
        let folder = open(directory.path, O_RDONLY | O_CLOEXEC)
        if folder >= 0 {
            fsync(folder)
            close(folder)
        }
    }

    /// Whether `name` is a temporary file that `write` makes for the file `target`: exactly
    /// `.<target>.<UUID>.tmp`, with a canonical (uppercase) UUID.
    static func isTemporaryName(_ name: String, for target: String) -> Bool {
        let prefix = ".\(target)."
        let suffix = ".tmp"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else {
            return false
        }
        let middle = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        guard let uuid = UUID(uuidString: middle) else { return false }
        return uuid.uuidString == middle
    }

    /// Removes the temporary files of `SecretFile.write` for the files named in `targets` that a crash left in
    /// `directory` (older than a minute, so the file of a run that is writing now stays). They hold what the final
    /// file would: a secret or its digests. Any other file, even `.*.tmp`, is not touched: the folder may be shared.
    static func removeOrphans(in directory: URL, targets: [String], now: Date = Date()) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where targets.contains(where: { isTemporaryName(name, for: $0) }) {
            let path = directory.appendingPathComponent(name).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let modified = attributes[.modificationDate] as? Date, now.timeIntervalSince(modified) > 60
            else { continue }
            unlink(path)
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
