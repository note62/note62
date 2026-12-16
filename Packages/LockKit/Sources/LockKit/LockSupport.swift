import Foundation

/// Source of cryptographic randomness. Production code uses ``SystemLockRandom``; tests inject a fixed source to get
/// reproducible output. Never use a deterministic source outside tests: it breaks nonce uniqueness.
public protocol LockRandom: Sendable {
    /// Returns exactly `count` random bytes.
    func bytes(_ count: Int) -> [UInt8]
}

/// The system CSPRNG (`SystemRandomNumberGenerator`: arc4random / getrandom).
public struct SystemLockRandom: LockRandom {
    public init() {}

    public func bytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

/// Policy for KDF parameters accepted when creating and opening key files. The upper bounds protect against a hostile key
/// file (synced from a server, for example) that would otherwise make the app allocate gigabytes or compute for minutes.
public struct LockPolicy: Sendable, Equatable {
    /// Accepted Argon2id pass counts.
    public let minimumTimeCost: Int
    public let maximumTimeCost: Int
    /// Accepted Argon2id memory in KiB.
    public let minimumMemoryKiB: Int
    public let maximumMemoryKiB: Int
    /// Highest accepted Argon2id lane count.
    public let maximumParallelism: Int

    public init(
        minimumTimeCost: Int, maximumTimeCost: Int, minimumMemoryKiB: Int, maximumMemoryKiB: Int,
        maximumParallelism: Int
    ) {
        self.minimumTimeCost = minimumTimeCost
        self.maximumTimeCost = maximumTimeCost
        self.minimumMemoryKiB = minimumMemoryKiB
        self.maximumMemoryKiB = maximumMemoryKiB
        self.maximumParallelism = maximumParallelism
    }

    /// True when the Argon2id costs are inside the bounds (and `m` is at least 8 KiB per lane, the Argon2 minimum).
    /// Shared with SyncKit, which applies the same bounds to the password KDF of an encrypted vault.
    public func accepts(timeCost: Int, memoryKiB: Int, parallelism: Int) -> Bool {
        (minimumTimeCost...maximumTimeCost).contains(timeCost)
            && (minimumMemoryKiB...maximumMemoryKiB).contains(memoryKiB)
            && (1...maximumParallelism).contains(parallelism) && memoryKiB >= 8 * parallelism
    }

    /// Production policy.
    ///
    /// - Argon2id: memory 19 MiB (the OWASP minimum configuration, 19 MiB with t = 2) up to 256 MiB, 2 to 6 passes, up to 4
    ///   lanes. The worst accepted file costs 256 MiB x 6 passes, a few seconds, not minutes.
    public static let standard = LockPolicy(
        minimumTimeCost: 2, maximumTimeCost: 6, minimumMemoryKiB: 19_456, maximumMemoryKiB: 262_144,
        maximumParallelism: 4)

    /// Weak policy for fast unit tests. Not part of the public API surface.
    @_spi(Testing) public static let testing = LockPolicy(
        minimumTimeCost: 1, maximumTimeCost: 6, minimumMemoryKiB: 8, maximumMemoryKiB: 262_144, maximumParallelism: 4)
}

/// Runs a crypto operation and converts any error that is not already a ``LockError`` (typically `CryptoKitError`).
func lockGuard<T>(_ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch let error as LockError {
        throw error
    } catch {
        throw LockError.cryptoFailure(String(describing: error))
    }
}

/// Helpers shared by the format code.
enum LockBytes {
    /// Constant-time equality for secret values (does not exit on the first differing byte).
    static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }

    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        constantTimeEquals([UInt8](lhs), [UInt8](rhs))
    }

    /// Best-effort zeroing of a buffer we own. Swift gives no hard guarantee (copies, `SymmetricKey` internals).
    static func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
    }

    static func wipe(_ bytes: inout [UInt8]) {
        for index in bytes.indices { bytes[index] = 0 }
    }

    /// Strict, canonical Base64: rejects whitespace, missing padding and non-zero trailing bits.
    static func decodeBase64(_ text: String) throws -> Data {
        guard let data = Data(base64Encoded: text), data.base64EncodedString() == text else {
            throw LockError.malformedFile("invalid base64")
        }
        return data
    }

    static func randomData(_ random: any LockRandom, _ count: Int) throws -> Data {
        let bytes = random.bytes(count)
        guard bytes.count == count else { throw LockError.randomSourceFailure }
        return Data(bytes)
    }

    static func isValidKeyID(_ kid: String) -> Bool {
        guard (1...64).contains(kid.utf8.count) else { return false }
        return kid.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
