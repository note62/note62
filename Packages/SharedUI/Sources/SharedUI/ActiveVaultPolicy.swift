import Foundation

/// Which vault session the Settings window works on when several vault windows are open. The Settings window is a
/// scene of its own, so the windows tell it: the session of the window the user is in is the one the settings
/// concern. Sessions are told apart by identity (two windows of one vault have a session each).
public enum ActiveVaultPolicy {
    public enum Event: Equatable, Sendable {
        /// The window opened another session, or closed its own (`previous` is the one it had).
        case sessionChanged(previous: ObjectIdentifier?)
        /// The window became the key window (the user came back to it).
        case windowBecameKey
    }

    public enum Action: Equatable, Sendable {
        /// The session of the window becomes the active one.
        case adopt
        /// The window gave up the active session: nothing is active any more.
        case release
        case keep
    }

    /// What the window does to the active session. `window` is its session now, `active` the one the Settings
    /// window works on now, `isKey` whether the window is the key window.
    public static func action(
        for event: Event, window: ObjectIdentifier?, active: ObjectIdentifier?, isKey: Bool
    ) -> Action {
        switch event {
        case .sessionChanged(let previous):
            if window != nil {
                // A window in the background does not take over from the one the user is in; the one that was
                // active keeps the role when it changes its own vault.
                return isKey || active == nil || active == previous ? .adopt : .keep
            }
            // Only the window whose session is the active one lets it go.
            if let previous, previous == active { return .release }
            return .keep
        case .windowBecameKey:
            return window == nil ? .keep : .adopt
        }
    }
}
