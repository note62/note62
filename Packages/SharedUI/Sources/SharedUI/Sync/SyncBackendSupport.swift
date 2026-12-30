import Foundation
import SyncKit
import VaultKit

/// The servers of a ``MemorySyncBackend`` by address.
final class MemoryPlaces: @unchecked Sendable {
    private let lock = NSLock()
    private var servers: [String: InMemoryRemoteServer] = [:]

    func set(_ server: InMemoryRemoteServer, at address: String) { lock.withLock { servers[address] = server } }
    func server(at address: String) -> InMemoryRemoteServer? { lock.withLock { servers[address] } }

    private var notices: [UUID: InterruptedConversion] = [:]
    func notice(_ vault: UUID) -> InterruptedConversion? { lock.withLock { notices[vault] } }
    func setNotice(_ notice: InterruptedConversion?, _ vault: UUID) { lock.withLock { notices[vault] = notice } }
}

/// The headers a backend was last asked to probe with.
final class RecordedHeaders: @unchecked Sendable {
    private let lock = NSLock()
    private var headers: [String: String] = [:]
    var value: [String: String] { lock.withLock { headers } }
    func set(_ new: [String: String]) { lock.withLock { headers = new } }
}

/// The states of ``MemorySyncBackend``, one per principal like the folders of ``LiveSyncBackend``.
final class StatesByPrincipal: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: InMemoryStateStorage] = [:]

    func set(_ storage: InMemoryStateStorage, for key: String) {
        lock.withLock { states[key] = storage }
    }

    func storage(for key: String) -> InMemoryStateStorage {
        lock.withLock {
            if let existing = states[key] { return existing }
            let created = InMemoryStateStorage()
            states[key] = created
            return created
        }
    }
}

extension LiveSyncBackend {
    /// The state in ``stateFolder(applicationSupport:vault:kind:principal:)``, used only for the folder it describes.
    static func stateStorage(
        applicationSupport: URL, vault: Vault, kind: SyncAdapterKind, principal: String
    ) -> FileSyncStateStorage {
        FileSyncStateStorage(
            directory: stateFolder(
                applicationSupport: applicationSupport, vault: vault.id, kind: kind, principal: principal),
            vault: vault)
    }
}
