import Foundation

/// Secret bytes in memory the object owns, overwritten with zeros when the last reference goes away. A plain `Data` stored in a
/// key would leave its bytes behind in freed memory; here the storage is not copy-on-write and not shared. Copies handed to
/// callers (``withBytes(_:)``) are short-lived and wiped right after use. Best-effort: Swift cannot rule out copies made by
/// the system libraries the bytes are passed to.
final class SecretBytes: @unchecked Sendable {
    let count: Int
    private let storage: UnsafeMutableRawPointer
    /// Test hook: receives the content of the storage after it was wiped, just before it is freed.
    private let released: (@Sendable ([UInt8]) -> Void)?

    init(_ bytes: Data, released: (@Sendable ([UInt8]) -> Void)? = nil) {
        count = bytes.count
        storage = UnsafeMutableRawPointer.allocate(byteCount: max(bytes.count, 1), alignment: 1)
        self.released = released
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress { storage.copyMemory(from: base, byteCount: count) }
        }
    }

    deinit {
        for offset in 0..<count { storage.storeBytes(of: 0, toByteOffset: offset, as: UInt8.self) }
        if let released { released(Array(UnsafeRawBufferPointer(start: storage, count: count))) }
        storage.deallocate()
    }

    /// A temporary copy of the bytes, wiped when `body` returns. `body` must not keep it.
    func withBytes<Result>(_ body: (Data) throws -> Result) rethrows -> Result {
        var copy = Data(UnsafeRawBufferPointer(start: storage, count: count))
        defer { LockBytes.wipe(&copy) }
        return try body(copy)
    }
}
