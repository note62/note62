#if os(macOS)
import AppKit

/// The quiet start of the app at login (docs/09, "Open at Login"): the app runs, no window opens. The rules only;
/// the app closes the windows and opens them.
///
/// The system opens no first window for such a start by itself. What it may still bring are the windows restored from
/// the last run, before or after the app learns how it was started: those are closed.
public struct LoginStart: Equatable, Sendable {
    /// The system started the app at login and no main window has been shown since.
    public private(set) var isQuiet = false
    private var hasRestoredWindows = false

    public init() {}

    /// Whether the event that started the app says that it was started as a login item. A start by the user, by a link
    /// or by a file is another event, or the same one without that mark.
    public static func isAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass),
            event.eventID == AEEventID(kAEOpenApplication),
            let reason = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))
        else { return false }
        let login = OSType(keyAELaunchedAsLogInItem)
        return reason.enumCodeValue == login || reason.typeCodeValue == login
    }

    /// The app finished launching by `event`. Returns whether the windows that are there have to be closed.
    public mutating func launched(by event: NSAppleEventDescriptor?) -> Bool {
        isQuiet = Self.isAtLogin(event)
        return isQuiet && hasRestoredWindows
    }

    /// The system restored the windows of the last run, or had none. Returns whether they have to be closed.
    public mutating func windowsRestored() -> Bool {
        hasRestoredWindows = true
        return isQuiet
    }

    /// A main window is in front: from now on the app behaves as after any other start.
    public mutating func mainWindowShown() {
        // A window that comes up before the restoring ends is a restored one, about to be closed.
        if hasRestoredWindows { isQuiet = false }
    }

    /// The restored windows are closed: a vault opened from now on is not taken by one of them.
    public var isSettled: Bool { hasRestoredWindows }

    /// Whether a dialog of the system (the permission of notifications and badges) may come up: not before a window
    /// that stays is there.
    public func mayAsk(hasWindow: Bool) -> Bool { !isQuiet || (hasRestoredWindows && hasWindow) }

    /// The vault that opens in the background, without a window: the one used last, after a quiet start only. `nil`
    /// when there is none or its folder cannot be reached (`canOpen`); the window then shows the usual state or error.
    public static func vaultToOpen(
        isQuiet: Bool, lastVault: UUID?, recents: [RecentVault], canOpen: (RecentVault) -> Bool
    ) -> RecentVault? {
        guard isQuiet, let lastVault, let recent = recents.first(where: { $0.id == lastVault }), canOpen(recent)
        else { return nil }
        return recent
    }

    /// Whether the app quits now that it has no window: never while it is started quietly, else by the icon in the
    /// menu bar.
    public func quitsAfterLastWindowClosed(iconEnabled: Bool) -> Bool {
        !isQuiet && CaptureDesk.quitsAfterLastWindowClosed(iconEnabled: iconEnabled)
    }
}
#endif
