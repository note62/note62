/// The vault that takes what is shared, when windows with different vaults are open (docs/10): the one of the window
/// that was active last. A window in the background never takes the place of another vault.
@MainActor
public final class ShareDestination {
    private weak var chosen: VaultSession?

    public init() {}

    /// `nil` when none was chosen yet, or its window is gone.
    public var session: VaultSession? {
        chosen.flatMap { $0.isStopped ? nil : $0 }
    }

    /// Offers `candidate`; returns whether it is the destination now. Without an active window (`isActive`: a scan that
    /// ended behind another window, the background refresh) it becomes the destination only when there is none.
    public func offer(_ candidate: VaultSession, isActive: Bool) -> Bool {
        guard !candidate.isStopped else { return false }
        if isActive || session == nil { chosen = candidate }
        return session === candidate
    }
}
