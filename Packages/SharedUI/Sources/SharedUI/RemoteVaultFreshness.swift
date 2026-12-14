import AgentKit
import Foundation

/// What a connection to a remote agent was made to: the agent of the settings and the rules the server was given.
struct RemoteTarget: Equatable {
    var id: String
    var address: String
    var agentID: String?
    var policy: ACPRemotePolicy?

    /// The same agent at the same address (the rules aside).
    func sameEndpoint(as other: RemoteTarget) -> Bool {
        id == other.id && address == other.address && agentID == other.agentID
    }
}

/// Tells whether the copy of the vault that the server made when a connection was opened still holds what the vault
/// holds. The server never refreshes it (docs/08), so the one value that matters is a generation of the vault: it only
/// goes up, whenever the content of the vault changes from any source (the watcher of the files, a write of the editor,
/// any item of a report of the synchronization: uploaded, downloaded, moved, deleted, merged, in conflict), whether a
/// connection exists or is just being made.
///
/// A connection is made after a synchronization of its own. What that synchronization reports is in the copy, so it
/// does not count against it; whatever else changes from the moment the connection begins to be made does.
struct RemoteVaultFreshness: Equatable {
    /// Goes up with every change of the vault.
    private(set) var generation = 0
    /// The generation the server's copy was made at; `nil` while there is none (or none that can be trusted).
    private(set) var copy: Int?
    /// The files the synchronization left off the server, as far as the copy goes: a message that attaches one of them
    /// does not go to this connection, whatever the generation says. Valid for the generation of `copy`.
    private(set) var unsynchronized: Set<String> = []
    private var started = 0
    private var tolerated = 0
    private var inOwnSync = false
    private var syncInFlight = false
    private var syncFailed = false

    /// The vault changed. `fromOwnSync`: it is an item of the report of the synchronization the connection began with.
    mutating func changed(fromReport: Bool = false) {
        generation += 1
        if fromReport, inOwnSync { tolerated += 1 }
    }

    /// A connection begins to be made: the synchronization that comes first is its own.
    mutating func beginConnect() {
        copy = nil
        started = generation
        tolerated = 0
        inOwnSync = true
        syncInFlight = true
    }

    mutating func connectSyncEnded(failed: Bool) {
        inOwnSync = false
        syncInFlight = false
        syncFailed = failed
    }

    mutating func record(unsynchronized paths: Set<String>) { unsynchronized = paths }

    /// The server made its copy (the connection is open).
    mutating func copyMade() { copy = started + tolerated }

    /// A synchronization before a message to an open connection begins or ends.
    mutating func syncBegan() { syncInFlight = true }

    mutating func syncEnded(failed: Bool) {
        syncInFlight = false
        syncFailed = failed
    }

    /// No connection (or none that the copy belongs to): everything starts again at the next one.
    mutating func reset() {
        copy = nil
        unsynchronized = []
        inOwnSync = false
        syncInFlight = false
        syncFailed = false
    }

    /// A message may go to the open connection: its copy is of this generation, and no synchronization is going or
    /// failed.
    var isCurrent: Bool { copy == generation && !syncInFlight && !syncFailed }
}
