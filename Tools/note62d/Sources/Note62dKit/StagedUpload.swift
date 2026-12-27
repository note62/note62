import Foundation
import SyncKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A file that is being received (docs/13): the bytes go piece by piece to a temporary file in a folder of the server
/// outside of the vault, and only a complete file that passes its checks is left there for the caller to move into
/// the vault. A refused, failed or abandoned upload removes its file.
///
/// One upload belongs to one request; it is not used from two places at once. The calls block on the disk.
final class StagedUpload: @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// More bytes than the limit or than the declared size.
        case tooLarge
        /// Fewer bytes than declared (the sender went away), or none.
        case incomplete
        case wrongChecksum
        case io
    }

    static let prefix = "upload-"

    let url: URL
    private(set) var size = 0
    private let limit: Int
    private let expectedSize: Int?
    private let checksum: String?
    private var hash = IncrementalContentHash()
    private var descriptor: Int32
    private var complete = false

    /// - Parameters:
    ///   - directory: made if missing and readable by the server alone.
    ///   - expectedSize: the size the sender declared; over the limit it is refused before anything is read.
    ///   - sha256: the declared checksum, 64 hexadecimal digits.
    init(directory: URL, limit: Int, expectedSize: Int? = nil, sha256: String? = nil) throws {
        if let expectedSize, expectedSize > limit { throw Failure.tooLarge }
        self.limit = min(limit, expectedSize ?? limit)
        self.expectedSize = expectedSize
        checksum = sha256?.lowercased()
        url = directory.appendingPathComponent(Self.prefix + UUID().uuidString)
        try Self.prepare(directory)
        // The mode of a new file as usual (the folder protects it): the file keeps it when it moves into the vault.
        descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw Failure.io }
    }

    deinit {
        if !complete { discard() }
    }

    private static func prepare(_ directory: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.io
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, chmod(directory.path, 0o700) == 0
        else { throw Failure.io }
    }

    func append(_ data: Data) throws {
        guard descriptor >= 0 else { throw Failure.io }
        guard data.count <= limit - size else {
            discard()
            throw Failure.tooLarge
        }
        let written = data.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
        guard written else {
            discard()
            throw Failure.io
        }
        size += data.count
        hash.update(data)
    }

    /// Checks the size and the checksum and flushes the file to the disk. Only then ``url`` may be used.
    func finish() throws {
        do {
            guard descriptor >= 0 else { throw Failure.io }
            guard size > 0, size >= expectedSize ?? 0 else { throw Failure.incomplete }
            if let checksum, hash.hex() != checksum { throw Failure.wrongChecksum }
            guard fsync(descriptor) == 0 else { throw Failure.io }
        } catch {
            discard()
            throw error
        }
        close(descriptor)
        descriptor = -1
        complete = true
    }

    /// Removes the file (also a finished one that was not moved away).
    func discard() {
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
        complete = true
        unlink(url.path)
    }

    /// Removes what a crash left behind; call it before anything is received.
    static func removeLeftovers(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            unlink(directory.appendingPathComponent(name).path)
        }
    }
}
