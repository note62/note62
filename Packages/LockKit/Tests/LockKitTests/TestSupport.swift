import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// Deterministic random source for tests: hands out the given chunks in order (when the size matches), then a counter stream.
final class ScriptedRandom: LockRandom, @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [[UInt8]]
    private var counter: UInt8 = 0

    init(_ chunks: [[UInt8]] = []) {
        self.chunks = chunks
    }

    func bytes(_ count: Int) -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if !chunks.isEmpty, chunks[0].count == count { return chunks.removeFirst() }
        return (0..<count).map { _ in
            counter &+= 1
            return counter
        }
    }
}

/// Random source that returns too few bytes.
struct BrokenRandom: LockRandom {
    func bytes(_ count: Int) -> [UInt8] { [] }
}

enum Fixtures {
    static let policy = LockPolicy.testing
    static let kdf = KDFParameters.argon2id(
        timeCost: 3, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 7, count: 16))

    /// A new key pair; classical unless a test asks for the hybrid suite (which needs macOS / iOS 26 and a CryptoKit with X-Wing).
    static func newKey(
        password: String = "correct horse", recovery: Bool = false, suite: LockKeySuite = .classical,
        random: any LockRandom = SystemLockRandom()
    ) throws -> LockKeyFile.Created {
        try LockKeyFile.create(
            password: password, suite: suite, withRecovery: recovery, kdf: kdf, policy: policy, random: random)
    }

    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lockkit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

func text(_ data: Data) -> String {
    String(bytes: data, encoding: .utf8) ?? ""
}

/// Splits a locked file into its lines.
func lines(of data: Data) -> [Data] {
    data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
}

func expectLockError<T>(_ expression: @autoclosure () throws -> T, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try expression()
        Issue.record("expected a LockError, but the call succeeded", sourceLocation: sourceLocation)
    } catch is LockError {
    } catch {
        Issue.record("expected a LockError, got \(error)", sourceLocation: sourceLocation)
    }
}

/// The metadata line of a locked file as a dictionary.
func metadata(of data: Data) throws -> [String: String] {
    let object = try JSONSerialization.jsonObject(with: lines(of: data)[1])
    guard let fields = object as? [String: String] else { throw LockError.malformedFile("test metadata") }
    return fields
}

/// The decoded `encKey` of a locked file.
func wrappedKey(of data: Data) throws -> Data {
    let fields = try metadata(of: data)
    guard let text = fields["encKey"], let bytes = Data(base64Encoded: text) else {
        throw LockError.malformedFile("test encKey")
    }
    return bytes
}
