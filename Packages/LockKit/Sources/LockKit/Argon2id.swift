import CArgon2
import Foundation

/// Argon2id (RFC 9106, version 1.3) through the vendored reference implementation (`CArgon2`, CC0 / Apache 2.0).
///
/// Neither CryptoKit nor swift-crypto offers Argon2, so the reference C code is compiled into LockKit. It is built portable
/// (no SSE) and without threads: lanes are computed one after another, which is why Note62 uses a single lane.
///
/// Public so that the password of an encrypted sync vault (SyncKit) uses this one implementation instead of a second copy.
public enum Argon2id {
    /// Argon2 version 1.3 (`0x13`), the only one used.
    private static let version: UInt32 = 0x13
    /// `ARGON2_FLAG_CLEAR_PASSWORD`: the library wipes its copy of the password and secret when it is done.
    private static let clearPassword: UInt32 = 1

    /// Derives `outputLength` bytes. `secret` and `associatedData` are only used by the RFC 9106 test vector.
    /// The caller validates the cost parameters against a ``LockPolicy`` first; this only reports what the library rejects.
    public static func derive(
        password: [UInt8], salt: [UInt8], secret: [UInt8] = [], associatedData: [UInt8] = [],
        timeCost: Int, memoryKiB: Int, lanes: Int, outputLength: Int = 32
    ) throws -> [UInt8] {
        guard (1...Int(UInt32.max)).contains(timeCost), (1...Int(UInt32.max)).contains(memoryKiB),
            (1...Int(UInt32.max)).contains(lanes), (4...1024).contains(outputLength)
        else { throw LockError.kdfParametersOutOfRange }
        var output = [UInt8](repeating: 0, count: outputLength)
        var password = password
        var secret = secret
        var associatedData = associatedData
        var salt = salt
        defer {
            for index in password.indices { password[index] = 0 }
            for index in secret.indices { secret[index] = 0 }
        }
        let status: Int32 = output.withUnsafeMutableBufferPointer { out in
            password.withUnsafeMutableBufferPointer { pwd in
                salt.withUnsafeMutableBufferPointer { saltBuffer in
                    secret.withUnsafeMutableBufferPointer { secretBuffer in
                        associatedData.withUnsafeMutableBufferPointer { adBuffer in
                            var context = argon2_context(
                                out: out.baseAddress, outlen: UInt32(outputLength),
                                pwd: pwd.baseAddress, pwdlen: UInt32(pwd.count),
                                salt: saltBuffer.baseAddress, saltlen: UInt32(saltBuffer.count),
                                secret: secretBuffer.baseAddress, secretlen: UInt32(secretBuffer.count),
                                ad: adBuffer.baseAddress, adlen: UInt32(adBuffer.count),
                                t_cost: UInt32(timeCost), m_cost: UInt32(memoryKiB), lanes: UInt32(lanes),
                                threads: UInt32(lanes), version: version, allocate_cbk: nil, free_cbk: nil,
                                flags: clearPassword)
                            return argon2_ctx(&context, Argon2_id)
                        }
                    }
                }
            }
        }
        guard status == 0 else {
            for index in output.indices { output[index] = 0 }
            throw LockError.cryptoFailure("Argon2id failed (code \(status))")
        }
        return output
    }
}
