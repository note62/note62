import Foundation

/// Which vault the Settings window works on when several vault windows are open. The Settings window is a scene of
/// its own, so the windows tell it: the vault of the window the user is in is the one the settings concern.
public enum ActiveVaultPolicy {
    public enum Event: Equatable, Sendable {
        /// The window opened another vault, or closed its vault (`previous` is the one it had).
        case vaultChanged(previous: UUID?)
        /// The window became the key window (the user came back to it).
        case windowBecameKey
    }

    public enum Action: Equatable, Sendable {
        /// The vault of the window becomes the active one.
        case adopt
        /// The window gave up the active vault: nothing is active any more.
        case release
        case keep
    }

    /// What the window does to the active vault. `window` is the vault of the window now, `active` the one the
    /// Settings window works on now.
    public static func action(for event: Event, window: UUID?, active: UUID?) -> Action {
        switch event {
        case .vaultChanged(let previous):
            if window != nil { return .adopt }
            if let previous, previous == active { return .release }
            return .keep
        case .windowBecameKey:
            // Also when the id is the same: two windows of one vault have a session each.
            return window == nil ? .keep : .adopt
        }
    }
}
