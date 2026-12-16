import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct Argon2idTests {
    private static let salt = Data("NaClNaClNaClNaCl".utf8)

    private func argon(
        passes: Int = 3, m: Int = 65_536, lanes: Int = 1, salt: Data = Argon2idTests.salt
    ) -> KDFParameters {
        KDFParameters.argon2id(timeCost: passes, memoryKiB: m, parallelism: lanes, salt: salt)
    }

    private func derived(_ kdf: KDFParameters, _ password: String, _ policy: LockPolicy) throws -> String {
        try kdf.deriveKey(password: password, policy: policy).withUnsafeBytes { Data($0) }.hexString
    }

    /// Encodes a key file the way the app stores it and reads it back.
    private func decodeKeyFile(_ file: LockKeyFile) throws -> LockKeyFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.dataDecodingStrategy = .base64
        return try decoder.decode(LockKeyFile.self, from: LockKeyStorage.encode(file))
    }

    // MARK: Known answers

    @Test func rfc9106TestVector() throws {
        // RFC 9106 section 5.3: Argon2id, t = 3, m = 32 KiB, p = 4, tag length 32, with secret and associated data.
        let tag = try Argon2id.derive(
            password: [UInt8](repeating: 1, count: 32), salt: [UInt8](repeating: 2, count: 16),
            secret: [UInt8](repeating: 3, count: 8), associatedData: [UInt8](repeating: 4, count: 12),
            timeCost: 3, memoryKiB: 32, lanes: 4, outputLength: 32)
        #expect(Data(tag).hexString == "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659")
    }

    @Test func matchesAnIndependentImplementation() throws {
        // Reference values from OpenSSL 3.4 (`openssl kdf ... ARGON2ID`), a different implementation than the vendored one.
        #expect(
            try derived(argon(), "correct horse", .standard)
                == "ed8d6a3c7894a111d5db0292d28e97ab2779ec7a62ccd600154ce7ec48ed225e")
        let somesalt = Data("somesaltsomesalt".utf8)
        #expect(
            try derived(argon(passes: 2, m: 19_456, salt: somesalt), "password", .standard)
                == "2b5dc4054886ec957ef59c73b661c54dd6fb274590b278f657c6d96aac8fa6d1")
        #expect(
            try derived(argon(passes: 3, m: 64, lanes: 4, salt: somesalt), "password", .testing)
                == "9cb56f6cad0c84f51536569e63acbc47d2fdefaeea4b4f711efb5409e37f34ca")
    }

    @Test func passwordIsNormalisedAndParametersChangeTheKey() throws {
        let base = argon(passes: 2, m: 19_456)
        #expect(try derived(base, "\u{00E9}", .standard) == derived(base, "e\u{0301}", .standard))
        #expect(try derived(base, "a", .standard) != derived(argon(passes: 3, m: 19_456), "a", .standard))
        #expect(try derived(base, "a", .standard) != derived(argon(passes: 2, m: 19_457), "a", .standard))
        #expect(try derived(base, "a", .standard) != derived(argon(passes: 2, m: 19_456, lanes: 2), "a", .standard))
    }

    // MARK: Format

    @Test func newKeyFilesUseArgon2id() throws {
        let kdf = argon(passes: 1, m: 64)
        let created = try LockKeyFile.create(
            password: "heslo", suite: .classical, withRecovery: true, kdf: kdf, policy: .testing)
        let encoded = text(try LockKeyStorage.encode(created.file)).filter { !$0.isWhitespace }
        #expect(encoded.contains("\"alg\":\"Argon2id\""))
        #expect(encoded.contains("\"memoryKiB\":64") && encoded.contains("\"parallelism\":1"))
        #expect(!encoded.contains("PBKDF2"))
        let decoded = try decodeKeyFile(created.file)
        #expect(decoded.passwordWrap?.kdf == kdf)
        let unlocked = try decoded.unlock(password: "heslo", policy: .testing)
        #expect(unlocked.publicKey == created.unlocked.publicKey)
        #expect(throws: LockError.wrongPassword) { _ = try decoded.unlock(password: "jine", policy: .testing) }
    }

    @Test func memoryAndParallelismAreBoundIntoTheWrap() throws {
        let created = try LockKeyFile.create(
            password: "heslo", suite: .classical, kdf: argon(passes: 1, m: 64), policy: .testing)
        let file = created.file
        let wrap = try #require(file.passwordWrap)
        for changed in [argon(passes: 1, m: 72), argon(passes: 1, m: 64, lanes: 2), argon(passes: 2, m: 64)] {
            let tampered = LockKeyFile(
                version: 1, kid: file.kid, createdAt: file.createdAt, publicKey: file.publicKey,
                passwordWrap: .init(kdf: changed, wrap: wrap.wrap), recoveryWrap: nil, retired: nil)
            #expect(throws: LockError.wrongPassword) { _ = try tampered.unlock(password: "heslo", policy: .testing) }
        }
    }

    @Test func pbkdf2AndUnknownAlgorithmsAreRefusedWithATypedError() throws {
        let created = try LockKeyFile.create(
            password: "heslo", suite: .classical, kdf: argon(passes: 1, m: 64), policy: .testing)
        let wrap = try #require(created.file.passwordWrap)
        let salt = Data((0x10..<0x20).map { UInt8($0) })
        for alg in ["PBKDF2-HMAC-SHA256", "scrypt", ""] {
            let old = KDFParameters(alg: alg, iterations: 600_000, salt: salt)
            #expect(throws: LockError.unsupportedKDF(alg)) { try old.validate(policy: .testing) }
            let file = LockKeyFile(
                version: 1, kid: created.file.kid, createdAt: created.file.createdAt, publicKey: created.file.publicKey,
                passwordWrap: .init(kdf: old, wrap: wrap.wrap), recoveryWrap: nil, retired: nil)
            // Through the encoded file, as an old file from disk would arrive.
            let decoded = try decodeKeyFile(file)
            #expect(throws: LockError.unsupportedKDF(alg)) {
                _ = try decoded.unlock(password: "heslo", policy: .testing)
            }
        }
    }

    // MARK: Parameter limits (a hostile key file must not stall or exhaust the app)

    @Test func standardPolicyRejectsOutOfRangeArgon2idParameters() throws {
        let rejected: [KDFParameters] = [
            argon(passes: 1, m: 65_536),  // too few passes
            argon(passes: 7, m: 65_536),  // too many passes
            argon(passes: 3, m: 19_455),  // below the minimum memory
            argon(passes: 3, m: 262_145),  // above the cap
            argon(passes: 3, m: Int(UInt32.max)),  // a 4 TiB request
            argon(passes: Int(UInt32.max), m: 65_536),
            argon(passes: 3, m: 65_536, lanes: 0), argon(passes: 3, m: 65_536, lanes: 5),
            argon(passes: 3, m: 65_536, lanes: -1), argon(passes: -3, m: 65_536), argon(passes: 3, m: -65_536),
            argon(passes: 3, m: Int.max), argon(passes: Int.max, m: 65_536),
            argon(salt: Data(repeating: 1, count: 15)), argon(salt: Data(repeating: 1, count: 65)),
            KDFParameters(alg: KDFParameters.argon2id, iterations: 3, salt: Self.salt),  // no memory, no lanes
            KDFParameters(alg: KDFParameters.argon2id, iterations: 3, salt: Self.salt, memoryKiB: 65_536),
        ]
        for parameters in rejected {
            #expect(throws: LockError.kdfParametersOutOfRange, "accepted \(parameters)") {
                _ = try parameters.deriveKey(password: "x", policy: .standard)
            }
        }
        let lowercase = KDFParameters(
            alg: "argon2id", iterations: 3, salt: Self.salt, memoryKiB: 65_536, parallelism: 1)
        #expect(throws: LockError.unsupportedKDF("argon2id")) { try lowercase.validate(policy: .standard) }
        // The edges of the accepted range pass validation (without running the KDF).
        for edge in [argon(passes: 2, m: 19_456), argon(passes: 6, m: 262_144, lanes: 4)] {
            try edge.validate(policy: .standard)
        }
    }

    @Test func hostileKeyFileIsRejectedBeforeAnyWork() throws {
        let created = try LockKeyFile.create(
            password: "heslo", suite: .classical, kdf: argon(passes: 1, m: 64), policy: .testing)
        let wrap = try #require(created.file.passwordWrap)
        let hostile = LockKeyFile(
            version: 1, kid: created.file.kid, createdAt: created.file.createdAt, publicKey: created.file.publicKey,
            passwordWrap: .init(kdf: argon(passes: 3, m: Int(UInt32.max)), wrap: wrap.wrap), recoveryWrap: nil,
            retired: nil)
        let elapsed = ContinuousClock().measure {
            #expect(throws: LockError.kdfParametersOutOfRange) { _ = try hostile.unlock(password: "heslo") }
        }
        #expect(elapsed < .seconds(1))
    }

    @Test func libraryRejectsInvalidShapes() {
        // Memory below 8 x lanes is invalid for Argon2 itself.
        #expect(throws: LockError.self) {
            _ = try Argon2id.derive(
                password: [1], salt: [UInt8](repeating: 1, count: 16), timeCost: 1, memoryKiB: 8, lanes: 2)
        }
        #expect(throws: LockError.self) {
            _ = try Argon2id.derive(
                password: [1], salt: [UInt8](repeating: 1, count: 4), timeCost: 1, memoryKiB: 64, lanes: 1)
        }
        let tooManyLanes = argon(passes: 1, m: 64, lanes: 8)
        #expect(throws: LockError.kdfParametersOutOfRange) { try tooManyLanes.validate(policy: .testing) }
    }
}
