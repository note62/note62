import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension LockKeyStorage {
    /// Writes `new` in place of `old` (the same pair with another password or recovery key), atomically and only when
    /// the file still is `old`: a change another window, `n62` or the synchronization made meanwhile is never
    /// overwritten. Throws ``LockError/keyFileChanged`` then, with the file left as it is.
    public func replace(_ old: LockKeyFile, with new: LockKeyFile) throws {
        try withLock {
            guard new.kid == old.kid, try loadKeyFiles().first(where: { $0.kid == old.kid }) == old else {
                throw LockError.keyFileChanged
            }
            try save(new)
        }
    }

    /// Runs `body` with the exclusive advisory lock (`flock(2)`) on `.note62/locked.json.lock`, which everybody who
    /// writes the keys of the vault takes. The empty lock file stays; the kernel releases the lock with the process.
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        let folder = vaultRoot.appendingPathComponent(".note62", isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw LockError.io("cannot create the .note62 folder")
        }
        let descriptor = open(folder.appendingPathComponent("locked.json.lock").path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw LockError.io("cannot open the lock file") }
        defer { _ = close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw LockError.io("cannot lock the lock file") }
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
}
