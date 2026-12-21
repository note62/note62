import Foundation

/// One ID of a vault on every device and on the server (#1008, `docs/06-sync.md`, "Sdílené ID vaultu").
///
/// The rule: the ID on the server wins if the server has one; if it has none, the local ID is written there. The
/// server's ID is the header `n62-vault.json` of an encrypted vault (ADR 0007, ADR 0008), otherwise the file
/// ``SyncedMetadata/vaultIDFile``. Nothing here changes the local ID: a device whose ID differs learns the server's
/// ID (``Outcome/differs(server:)``) and adopts it on its own (`VaultIDAdoption` in VaultKit).
public enum SharedVaultID {
    /// What the server said about the ID of the vault.
    public enum Outcome: Sendable, Equatable {
        /// The server has the local ID.
        case same
        /// The server had none; the local ID was written there.
        case published
        /// The server has another ID: the one the vault is to adopt.
        case differs(server: UUID)
        /// The server has none and cannot create a file exclusively (no SyncCapabilities/conditionalWrite):
        /// nothing was written, since two devices could both publish and the later one would replace the first.
        case unshared
    }

    private struct File: Codable {
        var vaultID: UUID
    }

    /// The content of ``SyncedMetadata/vaultIDFile``.
    public static func encode(_ id: UUID) -> Data {
        Data("{\"vaultID\":\"\(id.uuidString.lowercased())\"}\n".utf8)
    }

    /// The ID in the content of ``SyncedMetadata/vaultIDFile``; `nil` for anything else.
    public static func decode(_ data: Data) -> UUID? {
        (try? JSONDecoder().decode(File.self, from: data))?.vaultID
    }

    /// The ID of an encrypted vault, from the `vaultID` of its header: the 16 random bytes of ADR 0007 (base64url)
    /// are the bytes of the UUID, so every device and the server get the same one. A header whose `vaultID` is a
    /// UUID gives that UUID.
    public static func id(ofHeaderVaultID headerID: String) -> UUID? {
        if let uuid = UUID(uuidString: headerID) { return uuid }
        guard let bytes = Base64URL.decode(headerID), bytes.count == 16 else { return nil }
        return bytes.withUnsafeBytes { raw in
            UUID(uuid: raw.loadUnaligned(as: uuid_t.self))
        }
    }

    /// Applies the rule against `adapter` for a vault whose local ID is `local`. Reads one file (none for an
    /// encrypted vault) and writes one only when the server has no ID; the write never replaces an ID another
    /// device wrote meanwhile (`createOnly`, then the file is read again).
    ///
    /// - Throws: errors of the adapter; the caller tries again at a later run.
    public static func resolve(local: UUID, adapter: any SyncAdapter) async throws -> Outcome {
        if let encrypted = adapter as? EncryptedSyncAdapter {
            guard let server = id(ofHeaderVaultID: encrypted.headerVaultID) else {
                throw SyncAdapterError.rejected("the vault ID of the header is no ID")
            }
            return outcome(local: local, server: server)
        }
        if let server = try await serverFileID(adapter) { return outcome(local: local, server: server) }
        // Without `If-None-Match: *` honoured, `createOnly` is a stat before the write, not an exclusive create.
        guard adapter.capabilities.contains(.conditionalWrite) else { return .unshared }
        do {
            _ = try await adapter.write(SyncedMetadata.vaultIDFile, data: encode(local), condition: .createOnly)
            return .published
        } catch SyncAdapterError.preconditionFailed, SyncAdapterError.alreadyExists {
            // Another device was first: its ID wins.
            guard let server = try await serverFileID(adapter) else {
                throw SyncAdapterError.rejected("the vault ID on the server cannot be read")
            }
            return outcome(local: local, server: server)
        }
    }

    /// The kind of `error` for a log: its type and case or code, never its message (that may hold a path or a host).
    public static func reason(_ error: any Error) -> String {
        if let error = error as? SyncAdapterError {
            return "SyncAdapterError." + (String(describing: error).split(separator: "(").first.map(String.init) ?? "")
        }
        let bridged = error as NSError
        return "\(type(of: error)) \(bridged.domain) \(bridged.code)"
    }

    private static func outcome(local: UUID, server: UUID) -> Outcome {
        server == local ? .same : .differs(server: server)
    }

    /// The ID in the file on the server, `nil` when there is no file. A file that is there but holds no ID is an
    /// error, never "no ID": writing over it is not this device's call.
    private static func serverFileID(_ adapter: any SyncAdapter) async throws -> UUID? {
        guard try await adapter.stat(SyncedMetadata.vaultIDFile) != nil else { return nil }
        let file: RemoteFile
        do {
            file = try await adapter.read(SyncedMetadata.vaultIDFile)
        } catch SyncAdapterError.notFound {
            return nil
        }
        guard let id = decode(file.data) else {
            throw SyncAdapterError.rejected("\(SyncedMetadata.vaultIDFile) holds no vault ID")
        }
        return id
    }
}

extension SyncEngine {
    /// Applies ``SharedVaultID`` once per engine, after a successful run. A failure is no failure of the run: the
    /// next run asks again.
    func resolveSharedVaultID() async {
        guard let local = options.vaultID, sharedVaultID == nil else { return }
        do {
            sharedVaultID = try await SharedVaultID.resolve(local: local, adapter: adapter)
        } catch {
            report.sharedVaultIDFailure = SharedVaultID.reason(error)
        }
    }
}
