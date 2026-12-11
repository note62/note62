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
        let temporary = folder.appendingPathComponent(".\(destination.lastPathComponent).n62tmp-\(UUID().uuidString)")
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
