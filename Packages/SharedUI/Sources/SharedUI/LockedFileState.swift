import CryptoKit
import Foundation

/// The bytes of a locked note that were read or written last, as a hash.
final class LockedFileState: @unchecked Sendable {
    private let lock = NSLock()
    private var hash: SHA256.Digest
    private var storedPlain: Data?

    init(_ data: Data, plain: Data?) {
        hash = SHA256.hash(data: data)
        storedPlain = Self.worthKeeping(plain)
    }

    /// Only a note that has something to keep (a BOM, a CR, no final line ending) needs its bytes remembered.
    private static func worthKeeping(_ plain: Data?) -> Data? {
        guard let plain, plain.starts(with: [0xEF, 0xBB, 0xBF]) || plain.contains(0x0D) || plain.last != 0x0A
        else { return nil }
        return plain
    }

    /// The decrypted bytes of the version that was read or written last: what a save takes the BOM and line endings
    /// of the note from (the writer has no key to read the file).
    var plain: Data? {
        lock.lock()
        defer { lock.unlock() }
        return storedPlain
    }

    func set(_ data: Data, plain: Data?) {
        let value = SHA256.hash(data: data)
        let kept = Self.worthKeeping(plain)
        lock.lock()
        hash = value
        storedPlain = kept
        lock.unlock()
    }

    func matches(_ data: Data) -> Bool {
        let value = SHA256.hash(data: data)
        lock.lock()
        defer { lock.unlock() }
        return hash == value
    }
}
