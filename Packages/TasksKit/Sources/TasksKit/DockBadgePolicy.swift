import Foundation

/// What the system says about the app's badge permission (the badge switch in System Settings › Notifications).
public enum BadgeAuthorization: Sendable, Equatable {
    /// The app has never asked (the switch is not offered yet).
    case notRequested
    /// The user allowed badges.
    case allowed
    /// The user turned badges off; the app respects it and does not ask again.
    case denied
}

/// One step the Dock badge needs, decided by `DockBadgePolicy`.
public enum DockBadgeAction: Sendable, Equatable {
    /// Ask for the badge permission only (no alerts, no sounds).
    case requestAuthorization
    /// Show this number.
    case set(Int)
    /// Remove the badge.
    case clear
}

/// When the Dock badge asks for the permission, shows the number and clears it (docs/07). Pure: the system calls
/// live in the app, so the rules are tested without it.
public enum DockBadgePolicy {
    /// - Parameters:
    ///   - count: the number of tasks to show.
    ///   - authorization: the current state of the badge permission.
    ///   - alreadyAsked: the app has asked for the permission before (it never asks twice).
    ///   - enabled: the switch "Badge on the Dock icon" in Settings (#952); off, the badge is cleared and the app
    ///     never asks for the permission.
    public static func actions(
        count: Int, authorization: BadgeAuthorization, alreadyAsked: Bool, enabled: Bool = true
    ) -> [DockBadgeAction] {
        guard enabled else { return [.clear] }
        // Nothing to show: clear (harmless without the permission) and never ask just for an empty badge.
        guard count > 0 else { return [.clear] }
        switch authorization {
        case .allowed: return [.set(count)]
        case .denied: return []
        case .notRequested: return alreadyAsked ? [] : [.requestAuthorization]
        }
    }
}
