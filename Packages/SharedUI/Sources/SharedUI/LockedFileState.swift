import CryptoKit
import Foundation
import LockKit

/// The bytes of a locked note that were read or written last, as a hash.
final class LockedFileState: @unchecked Sendable {
    private let lock = NSLock()
    private var hash: SHA256.Digest
    private var storedPlain: Data?
    private var storedStampHash: String
    private var storedAppliedRecords: [String]?

    init(_ data: Data, plain: Data?) {
        hash = SHA256.hash(data: data)
        storedPlain = Self.worthKeeping(plain)
        storedStampHash = LockRewriteStamp.hash(of: data)
    }

    /// The version that was read or written last, as the deferred rewrites' progress names a file (docs/16).
    var stampHash: String {
        lock.lock()
        defer { lock.unlock() }
        return storedStampHash
    }

    /// The rewrite records the version that was read or written last has applied (docs/16), when known: kept by the
    /// editor, because the stamps of its file may be gone from the journal once another window saved the note twice.
    var appliedRecords: [String]? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedAppliedRecords
        }
        set {
            lock.lock()
            storedAppliedRecords = newValue
            lock.unlock()
        }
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

    /// A new version: `appliedRecords` are its applied rewrite records (`nil`: not known).
    func set(_ data: Data, plain: Data?, appliedRecords: [String]? = nil) {
        let value = SHA256.hash(data: data)
        let kept = Self.worthKeeping(plain)
        let stamp = LockRewriteStamp.hash(of: data)
        lock.lock()
        hash = value
        storedPlain = kept
        storedStampHash = stamp
        storedAppliedRecords = appliedRecords
        lock.unlock()
    }

    func matches(_ data: Data) -> Bool {
        let value = SHA256.hash(data: data)
        lock.lock()
        defer { lock.unlock() }
        return hash == value
    }
}

/// Serializes the replacement of a locked note's file: an editor save and a deferred rewrite each check that the file
/// is still the one they read and replace it inside this lock, so neither overwrites a version the other just wrote
/// (docs/16).
enum LockedNoteWrites {
    private static let lock = NSLock()

    static func serialized<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
