import Foundation

/// What the system index holds for a vault, kept by the app between launches: the identifier of every entry and the
/// fingerprint it was made from. With it a launch sends only the difference instead of deleting the entries of the
/// vault and making them again (docs/10, "Spotlight").
///
/// The state is trusted only when it is complete: ``SpotlightSynchronizer`` discards it before it writes to the
/// system index and saves it again when the write is over, so a state that exists never lags behind the index.
/// Methods are synchronous and thread safe; the synchronizer calls them off the main thread.
public protocol SpotlightStateStoring: Sendable {
    /// The saved state of the vault, `nil` when there is none (or it cannot be read).
    func load(vault: UUID) -> SpotlightSavedState?
    func save(_ state: SpotlightSavedState, vault: UUID)
    func discard(vault: UUID)
}

/// A state of a vault's entries as saved: what the entries are and when the vault was last built from scratch. The
/// system drops entries that outlive their expiration date, so the synchronizer builds the vault again before the
/// oldest entry (made at `built` or later) can expire.
public struct SpotlightSavedState: Sendable, Equatable, Codable {
    public var entries: [String: String]
    public var built: Date

    public init(entries: [String: String], built: Date) {
        self.entries = entries
        self.built = built
    }
}

/// The store of tests and of a host that does not persist.
public final class MemorySpotlightStateStore: SpotlightStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [UUID: SpotlightSavedState]

    public init(_ states: [UUID: SpotlightSavedState] = [:]) { self.states = states }

    public func load(vault: UUID) -> SpotlightSavedState? { lock.withLock { states[vault] } }
    public func save(_ state: SpotlightSavedState, vault: UUID) { lock.withLock { states[vault] = state } }
    public func discard(vault: UUID) { lock.withLock { states[vault] = nil } }
}

/// One JSON file per vault in a folder the host chooses (a cache folder: when the system clears it, the next launch
/// just makes the entries again).
public struct FileSpotlightStateStore: SpotlightStateStoring {
    /// A change of the format makes the older files unreadable, which is the same as having no state.
    static let version = 2

    private struct Stored: Codable {
        var version: Int
        var state: SpotlightSavedState
    }

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    private func file(_ vault: UUID) -> URL {
        directory.appendingPathComponent(vault.uuidString + ".json", isDirectory: false)
    }

    public func load(vault: UUID) -> SpotlightSavedState? {
        guard let data = try? Data(contentsOf: file(vault)),
            let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version
        else { return nil }
        return stored.state
    }

    /// A state that cannot be written is discarded, so it never stands for something the index does not hold.
    public func save(_ state: SpotlightSavedState, vault: UUID) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(version: Self.version, state: state))
            try data.write(to: file(vault), options: .atomic)
        } catch {
            discard(vault: vault)
        }
    }

    public func discard(vault: UUID) {
        try? FileManager.default.removeItem(at: file(vault))
    }
}
