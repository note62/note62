import Foundation

/// Decides which of the changes that the synchronization brings into the vault are the work of a remote agent (docs/08,
/// "Vzdálení agenti").
///
/// The agent runs on the server over a copy of the vault. The server puts what it changed into the vault at the end
/// of each turn (before it answers) and when the session ends, and the changes come to this device with the next
/// synchronization runs. So the tracker takes the changes of the runs that end while a turn is running and of the
/// first runs that end after it (`settlePasses`: a run that was already going when the turn ended may have looked at the
/// server before the agent's changes were in, the one after it has not). Then it stops listening, so the later work
/// of other devices is not blamed on the agent.
///
/// The window cannot tell the agent's changes from those another device made at the same time. The card that shows them
/// says "changed without your approval" and lists files; it does not name an author.
struct RemoteChangeTracker: Equatable {
    enum Phase: Equatable {
        /// Not listening.
        case idle
        /// A message was sent: runs that end now may bring the agent's changes.
        case turn
        /// The turn ended; this many more runs are taken.
        case settling(passesLeft: Int)
    }

    /// How many runs that end after a turn are taken.
    static let settlePasses = 2

    private(set) var phase = Phase.idle

    /// A message was sent to the agent.
    mutating func turnStarted() { phase = .turn }

    /// The turn is over (the agent answered, the turn was cancelled, the connection broke).
    mutating func turnEnded() {
        guard phase == .turn else { return }
        phase = .settling(passesLeft: Self.settlePasses)
    }

    /// The conversation ended: nothing that comes later is the agent's.
    mutating func reset() { phase = .idle }

    /// A synchronization run ended. Returns what to show as changed by the agent, `nil` when the run is not taken.
    mutating func runEnded(_ pull: SyncPull) -> SyncPull? {
        switch phase {
        case .idle:
            return nil
        case .turn:
            break
        case .settling(let left):
            phase = left > 1 ? .settling(passesLeft: left - 1) : .idle
        }
        return pull.isEmpty ? nil : pull
    }
}
