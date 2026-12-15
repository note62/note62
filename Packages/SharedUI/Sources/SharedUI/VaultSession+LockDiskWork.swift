import CryptoKit
import Foundation
import LockKit
import VaultKit

/// Tells the running transition that a target was written and verified (before its source is removed): the journal
/// then remembers how the file looked, so a recovery after a crash removes only a target that still looks like that.
enum PublishWitness {
    @TaskLocal static var record: (@Sendable (_ path: String, _ file: URL) -> Void)?

    static func published(_ path: String, in vault: Vault) {
        guard let record, let url = try? vault.url(for: path) else { return }
        record(path, url)
    }
}

// Encrypting and decrypting a note in place; runs off the main thread.
extension VaultSession {
    // MARK: - Disk work (off the main thread)

    /// Writes `Note.md.n62lock` (never over an existing file), checks it, and only then removes `Note.md`. The
    /// plain file is not moved to the Trash (that would keep the text) and not overwritten (docs/16: copies in the
    /// history, synchronization and backups stay). `stamp` records the rewrites the note includes for the encrypted
    /// bytes before the file is written (docs/16): a note is never there without its stamps, and when they cannot be
    /// written the note is not locked.
    nonisolated static func encryptInPlace(
        vault: Vault, path: String, key: LockPublicKey, stamp: RewriteStamping? = nil
    ) -> NoteLockOutcome {
        Result { try encryptThrowing(vault: vault, path: path, key: key, stamp: stamp) }
            .mapError { ($0 as? NoteLockFailure) ?? .failed("unexpected error") }
    }

    /// Records the rewrites a new encrypted file (its bytes, its path) includes.
    typealias RewriteStamping = @Sendable (_ encrypted: Data, _ lockedPath: String) throws -> Void

    private nonisolated static func encryptThrowing(
        vault: Vault, path: String, key: LockPublicKey, stamp: RewriteStamping?
    ) throws -> String {
        let source = try sourceURL(vault, path)
        let plain: Data
        do { plain = try Data(contentsOf: source) } catch { throw NoteLockFailure.unreadable(path) }
        let lockedPath = path + "." + LockedFile.pathExtension
        let encrypted: Data
        do { encrypted = try LockedFile.encrypt(plain, to: key) } catch {
            if error as? LockError == .hybridUnsupported { throw NoteLockFailure.hybridUnsupported }
            throw NoteLockFailure.failed("encryption failed")
        }
        do { try stamp?(encrypted, lockedPath) } catch {
            throw NoteLockFailure.failed("the progress of the link rewrites cannot be written")
        }
        try publish(encrypted, vault: vault, at: lockedPath)
        guard (try? Data(contentsOf: source)) == plain else { throw NoteLockFailure.sourceChanged(lockedPath) }
        do { try FileManager.default.removeItem(at: source) } catch {
            throw NoteLockFailure.failed("the plain file could not be removed")
        }
        return lockedPath
    }

    /// Decrypts `Note.md.n62lock` into `Note.md` (never over an existing file) and removes the locked file.
    nonisolated static func decryptInPlace(vault: Vault, path: String, session: LockSession) -> NoteLockOutcome {
        Result { try decryptThrowing(vault: vault, path: path, session: session) }
            .mapError { ($0 as? NoteLockFailure) ?? .failed("unexpected error") }
    }

    private nonisolated static func decryptThrowing(vault: Vault, path: String, session: LockSession) throws -> String {
        let source = try sourceURL(vault, path)
        let locked: Data
        do { locked = try Data(contentsOf: source) } catch { throw NoteLockFailure.unreadable(path) }
        let plain: Data
        do { plain = try session.decrypt(locked) } catch {
            if error as? LockError == .hybridUnsupported { throw NoteLockFailure.hybridUnsupported }
            throw NoteLockFailure.failed("the note cannot be decrypted")
        }
        let plainPath = String(path.dropLast(LockedFile.pathExtension.count + 1))
        try publish(plain, vault: vault, at: plainPath)
        guard (try? Data(contentsOf: source)) == locked else { throw NoteLockFailure.sourceChanged(plainPath) }
        do { try FileManager.default.removeItem(at: source) } catch {
            throw NoteLockFailure.failed("the locked file could not be removed")
        }
        return plainPath
    }

    /// A regular file inside the vault (not a link, not a folder).
    private nonisolated static func sourceURL(_ vault: Vault, _ path: String) throws -> URL {
        let url: URL
        do { url = try vault.url(for: path) } catch { throw NoteLockFailure.notAvailable(path) }
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        guard type == .typeRegular else { throw NoteLockFailure.notAvailable(path) }
        return url
    }

    /// Creates `path` without replacing anything and checks what was written.
    private nonisolated static func publish(_ data: Data, vault: Vault, at path: String) throws {
        do { try vault.createFile(data, at: path) } catch VaultError.alreadyExists {
            throw NoteLockFailure.destinationExists(path)
        } catch { throw NoteLockFailure.failed("the file cannot be written") }
        guard let url = try? vault.url(for: path), (try? Data(contentsOf: url)) == data else {
            throw NoteLockFailure.failed("the written file could not be verified")
        }
        PublishWitness.published(path, in: vault)
    }
}
