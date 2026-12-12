import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Publishing a file so that an existing destination is never replaced, also when it appears after any earlier
/// check: the data is written to a private temporary file (mode 0600, the content can be plain text of a note)
/// in the same folder and then linked to the destination with `link(2)`, which fails with `EEXIST`.
enum ExclusiveFile {
    /// Writes `data` to `destination`. Throws a ``CLIError`` when the destination exists or on any failure; the
    /// temporary file is always removed.
    static func publish(_ data: Data, to destination: URL) throws {
        let folder = destination.deletingLastPathComponent()
        // A fixed-length name: the name of a note may be near NAME_MAX, so it must not be part of this one.
        let temporary = folder.appendingPathComponent(".n62tmp-\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CLIError.failure("cannot write in \(folder.path): \(errnoText())") }
        defer { unlink(temporary.path) }
        var failure: String?
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress.map { $0 + offset }, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errnoText()
                    return
                }
                offset += written
            }
        }
        if failure == nil, fsync(descriptor) != 0 { failure = errnoText() }
        close(descriptor)
        if let failure { throw CLIError.failure("cannot write \(destination.lastPathComponent): \(failure)") }
        guard link(temporary.path, destination.path) == 0 else {
            if errno == EEXIST { throw CLIError.failure("already exists: \(destination.path)") }
            throw CLIError.failure("cannot create \(destination.lastPathComponent): \(errnoText())")
        }
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }
}

/// An exclusive advisory lock (`flock(2)`) that serializes the first creation of the lock keys of a vault.
/// The lock file `.note62/locked.json.lock` stays (it is empty; the kernel releases the lock with the process).
enum KeySetupLock {
    static func withLock<T>(vaultRoot: URL, _ body: () throws -> T) throws -> T {
        let folder = vaultRoot.appendingPathComponent(".note62", isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw CLIError.failure("cannot create \(folder.path)")
        }
        let path = folder.appendingPathComponent("locked.json.lock").path
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw CLIError.failure("cannot open the lock file \(path)") }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw CLIError.failure("cannot lock \(path)") }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
