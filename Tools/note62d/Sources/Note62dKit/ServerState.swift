import Foundation

/// Where the server is: indexing the vault for the first time, serving, or broken. The HTTP server starts
/// listening at once (so `/healthz` answers), the endpoints that need the index wait for `ready`.
public actor ServerState {
    public enum Phase: Sendable, Equatable {
        case starting
        case ready
        case failed(String)
    }

    public private(set) var phase = Phase.starting
    /// When the index last changed; the time stamp of the iCal feeds, so they stay the same while nothing changes.
    public private(set) var lastChange: Date

    public init(now: Date = Date()) {
        lastChange = now
    }

    func markReady(now: Date = Date()) {
        phase = .ready
        lastChange = now
    }

    func markFailed(_ message: String) {
        phase = .failed(message)
    }

    func noteChange(now: Date = Date()) {
        lastChange = now
    }
}
