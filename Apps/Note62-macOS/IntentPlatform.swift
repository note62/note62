import AppKit
import SharedUI
import VaultKit

/// What the App Intents (`Apps/Note62-Intents`) need from the Mac.
@MainActor
enum IntentPlatform {
    /// The windows that have restored their vault, the one the user works in first.
    static var models: [AppModel] {
        let open = NoteLinkOpener.shared.openModels
        guard let active = NoteLinkOpener.shared.activeModel else { return open }
        return [active] + open.filter { $0 !== active }
    }

    /// The app may run with the icon in the menu bar only, or have been started for an intent in the background.
    static func prepareWindow() {
        if NoteLinkOpener.shared.openModels.isEmpty { AppDelegate.openMainWindowIfNoneComesUp(forIntent: true) }
    }

    /// Brings the window forward in which an intent opened a note.
    static func show(_ session: VaultSession) {
        NSApp.activate(ignoringOtherApps: true)
        guard let model = models.first(where: { $0.session === session }),
            let window = WindowCloseGuard.window(of: model)
        else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// For the intents that show nothing. The vault gets a model of its own, as for the icon in the menu bar; the
    /// system does not end the app while something is left to be sent.
    static let background = IntentVaults(
        service: TaskNotifications.service,
        open: { vaultID in
            let model = MenuBarController.makeWindowless()
            model.remembersOpenedVaults = false
            guard await model.open(recentID: vaultID), let session = model.session else {
                model.shutdown()
                return nil
            }
            return BackgroundVault(session: session) { model.shutdown() }
        },
        finish: { work in
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [
                    .userInitiatedAllowingIdleSystemSleep, .automaticTerminationDisabled, .suddenTerminationDisabled,
                ],
                reason: "Sending what a shortcut wrote")
            Task {
                await work()
                ProcessInfo.processInfo.endActivity(activity)
            }
        })

    /// Whether names may be said.
    static var isUnlocked: Bool { NSApplication.shared.isProtectedDataAvailable }

    /// The Mac keeps no records: a vault can be written while the screen is locked, so nothing has to wait.
    static func leave(_ kind: IntentRecord.Kind, _ text: String, vault: UUID) throws {
        throw NoteIntentError(failure: .deviceLocked)
    }

    /// The folders Shortcuts leave out besides the protected and hidden ones: none, the Mac has no list of folders
    /// excluded from Spotlight (docs/10).
    static func exclusions() -> SpotlightSettings { SpotlightSettings() }
}
