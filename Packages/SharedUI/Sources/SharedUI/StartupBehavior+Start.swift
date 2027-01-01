import Foundation
import Observation
import VaultKit

// What a window does when it starts (Settings › General, docs/09, #1206).

extension StartupBehavior {
    /// Set on the first start of a version that has ``homePage``: a stored "reopen" is moved only then.
    public static let homePageMigratedKey = "startupHomePageMigrated"

    /// Returns true on the first call with these defaults and remembers it: the one start at which a stored
    /// "reopen" of a person with a home page becomes ``homePage``.
    public static func claimHomePageMigration(_ defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: homePageMigratedKey) else { return false }
        defaults.set(true, forKey: homePageMigratedKey)
        return true
    }

    /// The choice in force for the vault a window opens at its start. With a home page and no stored choice (or,
    /// once, a stored "reopen") the choice is ``homePage`` and is stored, so that Settings shows it.
    public static func atStart(_ defaults: UserDefaults, hasHomePage: Bool, movesReopen: Bool) -> StartupBehavior {
        let stored = defaults.string(forKey: storageKey)
        let choice = StartupBehavior(stored: stored)
        guard hasHomePage, stored == nil || (movesReopen && choice == .restore) else { return choice }
        defaults.set(StartupBehavior.homePage.rawValue, forKey: storageKey)
        return .homePage
    }

    /// The choices of the menu: ``homePage`` only while the open vault has a home page, unless no vault is open or
    /// it is the current value.
    public static func choices(openVaultHomePage: HomePage?, current: StartupBehavior) -> [StartupBehavior] {
        let offersHomePage = openVaultHomePage != HomePage.none || current == .homePage
        return allCases.filter { $0 != .homePage || offersHomePage }
    }
}

/// How a session fills its window when the vault is opened.
public enum VaultStart {
    /// Opened or switched to by hand: the tabs are restored and the home page is the active tab.
    case byHand
    /// No window shows the vault and none will (an App Intent): the tabs are restored, nothing else is opened.
    case restoreTabs
    /// No window shows the vault yet, or any more (``WindowlessVault``): the stored tabs are neither read nor changed until a
    /// window takes the session over (``VaultSession/fillWindow(_:)``).
    case withoutWindow
    /// A window starts: Settings › General decides.
    case window(UserDefaults, movesReopen: Bool)

    var isWithoutWindow: Bool { if case .withoutWindow = self { true } else { false } }
}

extension AppModel {
    /// Waits for the vault that is being opened, and for the start of its session.
    func waitWhileOpening() async {
        while isOpening {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = phase
                } onChange: {
                    continuation.resume()
                }
            }
            // The change comes before the new value is set.
            await Task.yield()
        }
        await session?.waitForStart()
    }

    /// What a window does when it starts: the vault used last, unless the choice is an empty window. A vault that was
    /// opened without a window is not opened again, only shown.
    public func startWindow(defaults: UserDefaults = .standard) async {
        let movesReopen = StartupBehavior.claimHomePageMigration(defaults)
        let stored = defaults.string(forKey: StartupBehavior.storageKey)
        guard StartupBehavior(stored: stored).restoresLastVault else { return }
        let start = VaultStart.window(defaults, movesReopen: movesReopen)
        if let session { await session.fillWindow(start) } else { await restoreLastVault(start: start) }
    }
}

extension VaultSession {
    /// A window shows the vault that was opened without one (``VaultStart/withoutWindow``); any other is filled already.
    func fillWindow(_ start: VaultStart) async {
        await waitForStart()
        // Cancelled: the window closed meanwhile.
        guard startMode.isWithoutWindow, !isStopped, !Task.isCancelled else { return }
        startMode = start
        if scanFailure == nil { await showNotesAtStart() }
    }

    /// Fills the window when the vault was opened, as ``startMode`` says.
    func showNotesAtStart() async {
        switch startMode {
        case .byHand:
            restoreWorkspace()
            // A card carried into a vault opened again (#1022) stays over the restored tabs, without a home page.
            if externalFile == nil { openHomePageOnStart() }
            // The home page is open when the start ends: a link that opens a note right after it (a closed vault
            // opened by `note62://open`) is not replaced by a daily note created in the meantime.
            await homeStartTask?.value
        case .restoreTabs:
            restoreWorkspace()
        case .withoutWindow:
            break
        case .window(let defaults, let movesReopen):
            let choice = StartupBehavior.atStart(defaults, hasHomePage: homePage != .none, movesReopen: movesReopen)
            var path: String?
            // Looked for before the tabs are dropped: without a usable home page they are restored.
            if choice == .homePage, managesTabs, externalFile == nil { path = await homePagePath() }
            // Stopped, or the window closed, while the daily note was made: the stored tabs stay as they were.
            guard !isStopped, !startMode.isWithoutWindow else { return }
            if let path, externalFile == nil {
                restoreWorkspace(withTabs: false)
                open(path)
            } else {
                restoreWorkspace()
            }
        }
    }
}
